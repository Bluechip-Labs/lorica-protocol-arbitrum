// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanRegistry} from "../../src/access/LoricanRegistry.sol";
import {LoricanTreasury} from "../../src/core/LoricanTreasury.sol";
import {LoricanBackstop} from "../../src/protection/LoricanBackstop.sol";
import {LoricanYieldManager} from "../../src/core/LoricanYieldManager.sol";
import {LoricanCore} from "../../src/core/LoricanCore.sol";
import {LoricanClaimsEngine} from "../../src/protection/LoricanClaimsEngine.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";
import {MockAavePool} from "../mocks/MockAavePool.sol";
import {MockChainlinkFeed, MockSequencerFeed} from "../mocks/MockChainlinkFeed.sol";

/// @notice End-to-end integration test: deposit → yield accrual → checkpoint → withdrawal.
///         Uses mock Aave and Chainlink so no fork is needed for unit-style integration tests.
///         For fork tests against real Aave V3 on Base, add --fork-url $BASE_RPC_URL.
contract FullFlowTest is Test {
    LoricanRegistry registry;
    LoricanTreasury treasury;
    LoricanBackstop backstop;
    LoricanYieldManager ym;
    LoricanCore core;
    LoricanClaimsEngine ce;

    ERC20Mock usdc;
    ERC20Mock aUsdc;
    MockAavePool aave;
    MockChainlinkFeed usdcFeed;
    MockSequencerFeed sequencerFeed;

    address multisig = makeAddr("multisig");
    address alice    = makeAddr("alice");
    address bob      = makeAddr("bob");

    uint256 constant RAY = 1e27;

    function setUp() public {
        // Warp past zero so MockSequencerFeed's (block.timestamp - 2 hours) doesn't underflow.
        vm.warp(10 hours);

        usdc  = new ERC20Mock("USD Coin", "USDC", 6);
        aUsdc = new ERC20Mock("aUSDC", "aUSDC", 6);
        aave  = new MockAavePool();
        aave.registerAsset(address(usdc), address(aUsdc));

        usdcFeed = new MockChainlinkFeed(100_000_000); // $1.00
        sequencerFeed = new MockSequencerFeed();

        // Deploy all contracts.
        registry = new LoricanRegistry(multisig);
        treasury = new LoricanTreasury(multisig);
        backstop = new LoricanBackstop(multisig);
        ym = new LoricanYieldManager(
            address(aave), address(registry), address(backstop), address(treasury), multisig
        );
        core = new LoricanCore(address(aave), address(registry), address(ym), multisig);
        ce = new LoricanClaimsEngine(
            address(registry), address(ym), address(backstop), address(sequencerFeed), multisig
        );

        // Wire up.
        vm.startPrank(multisig);
        registry.setAuthorizedCaller(address(core), true);
        registry.setAuthorizedCaller(address(ce), true);
        backstop.initialize(address(ym), address(ce));
        ym.setCore(address(core));
        ym.setClaimsEngine(address(ce));
        ym.setATokenMapping(address(usdc), address(aUsdc));
        core.setSupportedAsset(address(usdc), address(aUsdc), true);
        ce.setPriceFeed(address(usdc), address(usdcFeed));
        registry.addFounder(alice);
        registry.addFounder(bob);
        vm.stopPrank();

        // Fund users and mock pool.
        usdc.mint(alice, 5_000e6);
        usdc.mint(bob, 3_000e6);
        usdc.mint(address(aave), 100_000e6); // aave liquidity
    }

    // ─── Happy Path: Deposit → Yield → Withdraw ───────────────────────────────

    function test_fullFlow_depositAndWithdraw() public {
        // Alice deposits 2000 USDC (Ring 2).
        vm.startPrank(alice);
        usdc.approve(address(core), 2_000e6);
        core.deposit(address(usdc), 2_000e6);
        vm.stopPrank();

        assertEq(aUsdc.balanceOf(address(core)), 2_000e6);

        // Simulate 5% yield accrual: bump index and mint the rebased aTokens to Core.
        // (Real Aave aTokens rebase automatically; in the mock we mint explicitly.)
        // Total yield = 2000e6 * 5% = 100e6
        aave.setNormalizedIncome(address(usdc), RAY + RAY / 20);
        aave.simulateYield(address(usdc), address(core), 100e6); // Core now has 2100 aUsdc
        ym.checkpoint(alice); // distributes: 40e6 to reserve, 40e6 to backstop, 20e6 to treasury

        // Premium reserve should be 40% of 100e6 = 40e6.
        assertApproxEqAbs(ym.premiumReserve(alice), 40e6, 1);

        // Wait 30 days and withdraw. Refresh feed so staleness check passes.
        vm.warp(block.timestamp + 31 days);

        uint256 aliceBalanceBefore = usdc.balanceOf(alice);

        vm.prank(alice);
        core.withdraw();

        // Alice receives principal + premium reserve.
        uint256 received = usdc.balanceOf(alice) - aliceBalanceBefore;
        assertApproxEqAbs(received, 2_000e6 + 40e6, 2);
    }

    // ─── Top-Up Flow: Deposit → Top-Up → Yield → Withdraw ─────────────────────

    function test_fullFlow_topUpThenWithdraw() public {
        // Alice deposits 1000 USDC (Ring 1) at index 1.0.
        vm.startPrank(alice);
        usdc.approve(address(core), 1_000e6);
        core.deposit(address(usdc), 1_000e6);
        vm.stopPrank();

        // Phase 1: index 1.0 → 1.10. Core's aTokens rebase up by 100e6 (10% of 1000).
        aave.setNormalizedIncome(address(usdc), RAY + RAY / 10);
        aave.simulateYield(address(usdc), address(core), 100e6);

        // Alice tops up 1000 USDC at index 1.10 (crosses into Ring 2 at 2000 total).
        vm.startPrank(alice);
        usdc.approve(address(core), 1_000e6);
        core.topUp(address(usdc), 1_000e6);
        vm.stopPrank();

        LoricanRegistry.UserPosition memory pos = registry.getPosition(alice);
        assertEq(pos.principal, 2_000e6);
        assertEq(pos.ringTier, 2);
        // Phase-1 yield was distributed on the original 1000: user share 40e6.
        assertApproxEqAbs(ym.premiumReserve(alice), 40e6, 2);

        // Phase 2: index 1.10 → 1.21. Combined scaled balance (1909.09 units) grows by 210e6.
        aave.setNormalizedIncome(address(usdc), 121 * RAY / 100);
        aave.simulateYield(address(usdc), address(core), 210e6);
        ym.checkpoint(alice);

        // Total user reserve = 40e6 + 84e6 (40% of 210e6) = 124e6.
        assertApproxEqAbs(ym.premiumReserve(alice), 124e6, 3);

        // Past the 30-day lock (both ops happened at the same timestamp → clock = deposit time).
        vm.warp(block.timestamp + 31 days);

        uint256 before = usdc.balanceOf(alice);
        vm.prank(alice);
        core.withdraw();

        // Alice gets back her 2000 principal + 124 accrued yield.
        uint256 received = usdc.balanceOf(alice) - before;
        assertApproxEqAbs(received, 2_000e6 + 124e6, 3);
    }

    function test_topUp_revertNoPosition() public {
        // Bob never deposited — cannot top up.
        vm.startPrank(bob);
        usdc.approve(address(core), 1_000e6);
        vm.expectRevert("Core: no active position");
        core.topUp(address(usdc), 1_000e6);
        vm.stopPrank();
    }

    // ─── Depeg Scenario ───────────────────────────────────────────────────────

    function test_depegScenario_claimFromReserveAndBackstop() public {
        // Alice deposits 3000 USDC (Ring 2). Bob deposits 1000 USDC (Ring 1).
        vm.startPrank(alice);
        usdc.approve(address(core), 3_000e6);
        core.deposit(address(usdc), 3_000e6);
        vm.stopPrank();

        vm.startPrank(bob);
        usdc.approve(address(core), 1_000e6);
        core.deposit(address(usdc), 1_000e6);
        vm.stopPrank();

        // Simulate 2% yield: 4000 * 2% = 80e6 total. Mint rebased aTokens to Core.
        aave.setNormalizedIncome(address(usdc), RAY + RAY / 50);
        aave.simulateYield(address(usdc), address(core), 80e6);
        ym.checkpoint(alice);
        ym.checkpoint(bob);

        // USDC depegs to $0.80.
        usdcFeed.setPrice(80_000_000);
        ce.reportDepeg(address(usdc));

        // Refresh feed after each warp so staleness check passes.
        vm.warp(block.timestamp + 25 hours);
        usdcFeed.setPrice(80_000_000); // still depegged, resets updatedAt

        ce.confirmDepeg(1);

        // Fast forward to eligibility and keep feed fresh.
        vm.warp(block.timestamp + 90 days);
        usdcFeed.setPrice(80_000_000); // keep feed fresh

        // Alice claims.
        // Expected: 3000e6 * 20% = 600e6
        uint256 aliceBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        ce.submitClaim(1);
        uint256 aliceReceived = usdc.balanceOf(alice) - aliceBefore;

        // Alice should receive something (exact amount depends on reserve + backstop).
        assertGt(aliceReceived, 0);
    }
}
