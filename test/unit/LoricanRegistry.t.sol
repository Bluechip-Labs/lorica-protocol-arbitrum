// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanRegistry} from "../../src/access/LoricanRegistry.sol";

contract LoricanRegistryTest is Test {
    LoricanRegistry registry;

    address multisig = makeAddr("multisig");
    address core     = makeAddr("core");
    address alice    = makeAddr("alice");
    address bob      = makeAddr("bob");
    address usdc     = makeAddr("usdc");

    function setUp() public {
        registry = new LoricanRegistry(multisig);
        vm.prank(multisig);
        registry.setAuthorizedCaller(core, true);
    }

    // ─── Founder Management ───────────────────────────────────────────────────

    function test_addFounder() public {
        vm.prank(multisig);
        registry.addFounder(alice);
        assertTrue(registry.isFounder(alice));
        assertEq(registry.founderCount(), 1);
    }

    function test_addFounder_revertNotMultisig() public {
        vm.prank(alice);
        vm.expectRevert("Registry: not multisig");
        registry.addFounder(alice);
    }

    function test_addFounder_revertAlreadyFounder() public {
        vm.startPrank(multisig);
        registry.addFounder(alice);
        vm.expectRevert("Registry: already founder");
        registry.addFounder(alice);
        vm.stopPrank();
    }

    function test_addFounder_revertMaxFounders() public {
        vm.startPrank(multisig);
        for (uint256 i = 0; i < 10; i++) {
            registry.addFounder(makeAddr(string(abi.encodePacked("founder", i))));
        }
        vm.expectRevert("Registry: founders full");
        registry.addFounder(alice);
        vm.stopPrank();
    }

    function test_removeFounder() public {
        vm.startPrank(multisig);
        registry.addFounder(alice);
        registry.removeFounder(alice);
        vm.stopPrank();
        assertFalse(registry.isFounder(alice));
        assertEq(registry.founderCount(), 0);
    }

    function test_removeFounder_revertActivePosition() public {
        vm.prank(multisig);
        registry.addFounder(alice);
        vm.prank(core);
        registry.registerPosition(alice, usdc, 500e6);

        vm.prank(multisig);
        vm.expectRevert("Registry: founder has active position");
        registry.removeFounder(alice);
    }

    // ─── Ring Tier Assignment ─────────────────────────────────────────────────

    function test_getRingTier_ring1() public view {
        assertEq(registry.getRingTier(1e6), 1);
        assertEq(registry.getRingTier(1_000e6), 1); // exactly $1,000
    }

    function test_getRingTier_ring2() public view {
        assertEq(registry.getRingTier(1_001e6), 2);
        assertEq(registry.getRingTier(5_000e6), 2); // exactly $5,000
    }

    function test_getRingTier_ring3() public view {
        assertEq(registry.getRingTier(5_001e6), 3);
        assertEq(registry.getRingTier(15_000e6), 3); // exactly $15,000
    }

    function test_getRingTier_revertZero() public {
        vm.expectRevert("Registry: zero amount");
        registry.getRingTier(0);
    }

    function test_getRingTier_revertExceedsCap() public {
        vm.expectRevert("Registry: exceeds ring 3 cap");
        registry.getRingTier(15_001e6);
    }

    // ─── Position Registration ────────────────────────────────────────────────

    function test_registerPosition_success() public {
        vm.prank(multisig);
        registry.addFounder(alice);

        vm.prank(core);
        registry.registerPosition(alice, usdc, 3_000e6);

        LoricanRegistry.UserPosition memory pos = registry.getPosition(alice);
        assertTrue(pos.active);
        assertEq(pos.principal, 3_000e6);
        assertEq(pos.ringTier, 2);
        assertEq(pos.asset, usdc);
        assertEq(registry.totalDeposited(), 3_000e6);
    }

    function test_registerPosition_revertNotFounder() public {
        vm.prank(core);
        vm.expectRevert("Registry: not a founder");
        registry.registerPosition(alice, usdc, 500e6);
    }

    function test_registerPosition_revertAlreadyActive() public {
        vm.prank(multisig);
        registry.addFounder(alice);
        vm.startPrank(core);
        registry.registerPosition(alice, usdc, 500e6);
        vm.expectRevert("Registry: position already active");
        registry.registerPosition(alice, usdc, 500e6);
        vm.stopPrank();
    }

    function test_registerPosition_revertGlobalCap() public {
        // Register multiple founders up to near the cap.
        vm.startPrank(multisig);
        for (uint256 i = 0; i < 4; i++) {
            address f = makeAddr(string(abi.encodePacked("f", i)));
            registry.addFounder(f);
            vm.stopPrank();
            vm.prank(core);
            registry.registerPosition(f, usdc, 12_000e6); // 4 x 12k = 48k
            vm.startPrank(multisig);
        }
        registry.addFounder(alice);
        vm.stopPrank();

        vm.prank(core);
        vm.expectRevert("Registry: global cap exceeded");
        registry.registerPosition(alice, usdc, 3_000e6); // would push to 51k
    }

    // ─── Eligibility Windows ──────────────────────────────────────────────────

    function test_isEligibleForClaim_before90Days() public {
        _setupAlicePosition(500e6);
        vm.warp(block.timestamp + 89 days);
        assertFalse(registry.isEligibleForClaim(alice));
    }

    function test_isEligibleForClaim_at90Days() public {
        _setupAlicePosition(500e6);
        vm.warp(block.timestamp + 90 days);
        assertTrue(registry.isEligibleForClaim(alice));
    }

    function test_isWithdrawable_before30Days() public {
        _setupAlicePosition(500e6);
        vm.warp(block.timestamp + 29 days);
        assertFalse(registry.isWithdrawable(alice));
    }

    function test_isWithdrawable_at30Days() public {
        _setupAlicePosition(500e6);
        vm.warp(block.timestamp + 30 days);
        assertTrue(registry.isWithdrawable(alice));
    }

    // ─── Helpers ──────────────────────────────────────────────────────────────

    function _setupAlicePosition(uint256 amount) internal {
        vm.prank(multisig);
        registry.addFounder(alice);
        vm.prank(core);
        registry.registerPosition(alice, usdc, amount);
    }
}
