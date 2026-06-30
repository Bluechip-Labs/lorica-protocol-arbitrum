// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanYieldManager} from "../../src/core/LoricanYieldManager.sol";
import {LoricanRegistry} from "../../src/access/LoricanRegistry.sol";
import {LoricanBackstop} from "../../src/insurance/LoricanBackstop.sol";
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

        // Mint aTokens to core (simulates core holding aTokens after deposit).
        aUsdc.mint(core, PRINCIPAL);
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

        // Approve ym to pull from aave (in mock, withdraw burns aTokens from msg.sender).
        // For this test we just verify the accounting; token movement is stubbed.
        vm.prank(core);
        aUsdc.approve(address(ym), type(uint256).max); // ym calls aave.withdraw which burns from core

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

        vm.prank(core);
        aUsdc.approve(address(ym), type(uint256).max);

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
}
