// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanRegistry} from "../../src/access/LoricanRegistry.sol";
import {LoricanTreasury} from "../../src/core/LoricanTreasury.sol";
import {LoricanBackstop} from "../../src/insurance/LoricanBackstop.sol";
import {LoricanYieldManager} from "../../src/core/LoricanYieldManager.sol";
import {LoricanCore} from "../../src/core/LoricanCore.sol";
import {LoricanClaimsEngine} from "../../src/insurance/LoricanClaimsEngine.sol";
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

        // Simulate 5% yield accrual (normalizedIncome increases by 5%).
        aave.setNormalizedIncome(address(usdc), RAY + RAY / 20);
        ym.checkpoint(alice); // distribute yield

        // Premium reserve should be 40% of 5% of 2000 = 40e6.
        assertApproxEqAbs(ym.premiumReserve(alice), 40e6, 1);

        // Wait 30 days and withdraw.
        vm.warp(block.timestamp + 31 days);

        uint256 aliceBalanceBefore = usdc.balanceOf(alice);

        vm.prank(alice);
        core.withdraw();

        // Alice should have received her principal + premium reserve.
        uint256 received = usdc.balanceOf(alice) - aliceBalanceBefore;
        assertApproxEqAbs(received, 2_000e6 + 40e6, 2); // principal + 40e6 reserve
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

        // Simulate 2% yield accrual.
        aave.setNormalizedIncome(address(usdc), RAY + RAY / 50);
        ym.checkpoint(alice);
        ym.checkpoint(bob);

        // USDC depegs to $0.80.
        usdcFeed.setPrice(80_000_000);
        ce.reportDepeg(address(usdc));

        vm.warp(block.timestamp + 25 hours);
        ce.confirmDepeg(1);

        // Fast forward to eligibility.
        vm.warp(block.timestamp + 90 days);
        usdcFeed.setUpdatedAt(block.timestamp); // keep feed fresh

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
