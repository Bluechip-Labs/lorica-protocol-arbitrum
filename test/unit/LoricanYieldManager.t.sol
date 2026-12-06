// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanYieldManager} from "../../src/core/LoricanYieldManager.sol";
import {LoricanRegistry} from "../../src/access/LoricanRegistry.sol";
import {LoricanBackstop} from "../../src/protection/LoricanBackstop.sol";
import {LoricanTreasury} from "../../src/core/LoricanTreasury.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";
import {MockAavePool} from "../mocks/MockAavePool.sol";

contract LoricanYieldManagerTest is Test {
    LoricanYieldManager ym;
    LoricanRegistry registry;
    LoricanBackstop backstop;
    LoricanTreasury treasury;
    MockAavePool aave;

    ERC20Mock usdc;
    ERC20Mock aUsdc;

    address multisig = makeAddr("multisig");
    address core     = makeAddr("core");
    address alice    = makeAddr("alice");

    uint256 constant RAY = 1e27;
    uint256 constant PRINCIPAL = 1_000e6; // $1,000 USDC

    function setUp() public {
        usdc  = new ERC20Mock("USD Coin", "USDC", 6);
        aUsdc = new ERC20Mock("aUSDC", "aUSDC", 6);
        aave  = new MockAavePool();
        aave.registerAsset(address(usdc), address(aUsdc));

        registry = new LoricanRegistry(multisig);
        backstop = new LoricanBackstop(multisig);
        treasury = new LoricanTreasury(multisig);

        ym = new LoricanYieldManager(
            address(aave),
            address(registry),
            address(backstop),
            address(treasury),
            multisig
        );

        vm.startPrank(multisig);
        ym.setCore(core);
        ym.setATokenMapping(address(usdc), address(aUsdc));
        registry.setAuthorizedCaller(core, true);
        registry.setAuthorizedCaller(address(ym), true); // ym needs to read positions
        registry.addFounder(alice);
        backstop.initialize(address(ym), makeAddr("ceStub"));
        vm.stopPrank();

        // Register alice's position.
        vm.prank(core);
        registry.registerPosition(alice, address(usdc), PRINCIPAL);

        // Mint USDC to aave (simulates Aave holding underlying).
        usdc.mint(address(aave), 10_000e6);

        // Mint aTokens to core and approve YieldManager to pull them.
        // In production this approval is set by Core.setSupportedAsset(); here core
        // is a plain address so we set it directly.
        aUsdc.mint(core, PRINCIPAL);
        vm.prank(core);
        aUsdc.approve(address(ym), type(uint256).max);
    }

    // ─── First Checkpoint (index snapshot) ───────────────────────────────────

    function test_firstCheckpoint_recordsIndex() public {
        ym.checkpoint(alice);
        assertEq(ym.userYieldIndex(alice), RAY);
        assertEq(ym.premiumReserve(alice), 0);
    }

    // ─── Yield Accrual ────────────────────────────────────────────────────────

    function test_checkpoint_distributeYield() public {
        ym.checkpoint(alice); // sets index

        // Increase normalizedIncome by 1% (1e27 → 1.01e27).
        uint256 newIndex = RAY + RAY / 100;
        aave.setNormalizedIncome(address(usdc), newIndex);

        // Expected total yield = 1000e6 * 0.01 = 10e6
        // User share  = 4e6 (40%)
        // Backstop    = 4e6 (40%)
        // Protocol    = 2e6 (20%)

        ym.checkpoint(alice);

        // User premium reserve should be credited 40%.
        assertApproxEqAbs(ym.premiumReserve(alice), 4e6, 1); // allow 1 unit rounding
        assertEq(ym.userYieldIndex(alice), newIndex);
    }

    function test_checkpoint_zeroYield_noop() public {
        ym.checkpoint(alice);
        // No index change — second checkpoint should be a no-op.
        ym.checkpoint(alice);
        assertEq(ym.premiumReserve(alice), 0);
    }

    // ─── Multiple Checkpoints ─────────────────────────────────────────────────

    function test_multipleCheckpoints_accumulate() public {
        ym.checkpoint(alice);

        uint256 step = RAY / 100; // 1% per step

        for (uint256 i = 1; i <= 3; i++) {
            aave.setNormalizedIncome(address(usdc), RAY + step * i);
            ym.checkpoint(alice);
        }

        // Total yield = 3 steps * 10e6 = 30e6
        // User share total = 12e6
        assertApproxEqAbs(ym.premiumReserve(alice), 12e6, 3);
    }

    // ─── Rounding ─────────────────────────────────────────────────────────────

    function test_rounding_dustGoesToProtocol() public {
        ym.checkpoint(alice);

        // Bump index by an odd amount that creates rounding.
        aave.setNormalizedIncome(address(usdc), RAY + 1); // tiny increment

        vm.prank(core);
        aUsdc.approve(address(ym), type(uint256).max);

        ym.checkpoint(alice); // should not revert even with dust
    }

    // ─── Regression: yield must be measured against the deposit-time index ─────
    // On mainnet the Aave index is already > RAY when a position opens. The yield
    // must be principal * (currentIndex - depositIndex) / depositIndex — NOT / RAY,
    // which over-distributes by a factor of depositIndex/RAY and drains Core.

    function test_checkpoint_depositAtElevatedIndex_usesTrueYield() public {
        // Simulate a mature market: index already at 1.10 when the position opens.
        uint256 depositIdx = 110 * RAY / 100; // 1.10e27
        aave.setNormalizedIncome(address(usdc), depositIdx);

        ym.checkpoint(alice); // first checkpoint snapshots the deposit index
        assertEq(ym.depositIndex(alice), depositIdx);
        assertEq(ym.userYieldIndex(alice), depositIdx);

        // Index rises to 1.21 — a true +10% on alice's scaled balance.
        aave.setNormalizedIncome(address(usdc), 121 * RAY / 100); // 1.21e27
        ym.checkpoint(alice);

        // True yield = 1000e6 * (1.21-1.10)/1.10 = 100e6; user share (40%) = 40e6.
        // The old /RAY formula would have credited 44e6 (from an inflated 110e6 yield).
        assertApproxEqAbs(ym.premiumReserve(alice), 40e6, 2);
    }

    // ─── Top-Up: blended deposit index keeps yield accrual exact ──────────────
    // A top-up adds funds at the current (higher) index. The blended depositIndex must
    // make future yield accrue on the combined scaled balance — new funds never earn
    // retroactively, existing funds keep their basis.

    function test_recordTopUp_blendedIndexYieldsExactAccrual() public {
        // Phase 0: first checkpoint at index 1.0 (deposit index).
        ym.checkpoint(alice);
        assertEq(ym.depositIndex(alice), RAY);

        // Phase 1: index 1.0 → 1.10. True yield on 1000 principal = 100e6; user share 40e6.
        aave.setNormalizedIncome(address(usdc), 110 * RAY / 100);

        // Simulate the Aave supply that a real top-up performs: core receives the aTokens.
        aUsdc.mint(core, PRINCIPAL);

        // Top up 1000e6 at index 1.10 (recordTopUp checkpoints phase-1 yield, then blends).
        vm.prank(core);
        ym.recordTopUp(alice, PRINCIPAL);
        vm.prank(core);
        registry.topUpPosition(alice, PRINCIPAL); // principal → 2000e6

        // After phase 1, user reserve should hold the 40e6 from the original 1000.
        assertApproxEqAbs(ym.premiumReserve(alice), 40e6, 2);

        // Phase 2: index 1.10 → 1.21. Combined scaled balance = 1000 + 1000*(1.0/1.10)
        // = 1909.09 units; true yield = 1909.09 * (1.21-1.10) = 210e6; user share 84e6.
        aave.setNormalizedIncome(address(usdc), 121 * RAY / 100);
        ym.checkpoint(alice);

        // Total user premium reserve = 40e6 (phase 1) + 84e6 (phase 2) = 124e6.
        // Critically NOT 40e6 + 0.4*(2000*0.11/1.0)=40+88=128e6, which the naive
        // "new funds earn from index 1.0" mistake would produce.
        assertApproxEqAbs(ym.premiumReserve(alice), 124e6, 3);
    }

    function test_recordTopUp_revertNotCore() public {
        ym.checkpoint(alice);
        vm.prank(alice);
        vm.expectRevert("YM: not core");
        ym.recordTopUp(alice, PRINCIPAL);
    }

    // ─── Regression: settling a position resets yield tracking ────────────────
    // Without the reset, a withdraw→re-deposit would measure yield across the index
    // gap accumulated while the user held no position, distributing spurious yield.

    function test_settle_resetsYieldIndex_soRedepositIsClean() public {
        uint256 idx = RAY + RAY / 10; // 1.10e27
        aave.setNormalizedIncome(address(usdc), idx);
        ym.checkpoint(alice);

        // settlePremiumReserve is the position-closing hook (called by Core on withdraw).
        vm.prank(core);
        ym.settlePremiumReserve(alice);
        assertEq(ym.userYieldIndex(alice), 0);
        assertEq(ym.depositIndex(alice), 0);

        // Index climbs sharply while alice holds NO position.
        aave.setNormalizedIncome(address(usdc), RAY * 2); // 2.0e27

        // Alice re-deposits: old position closed, new one registered.
        vm.startPrank(core);
        registry.closePosition(alice);
        registry.registerPosition(alice, address(usdc), PRINCIPAL);
        vm.stopPrank();

        // First checkpoint of the NEW position must only re-initialize — no distribution.
        ym.checkpoint(alice);
        assertEq(ym.premiumReserve(alice), 0);
        assertEq(ym.depositIndex(alice), RAY * 2);
    }
}
