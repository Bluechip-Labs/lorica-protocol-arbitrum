// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LoricanBackstop} from "../../src/protection/LoricanBackstop.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";

contract LoricanBackstopTest is Test {
    LoricanBackstop backstop;
    ERC20Mock usdc;
    ERC20Mock usdt;

    address multisig      = makeAddr("multisig");
    address yieldManager  = makeAddr("yieldManager");
    address claimsEngine  = makeAddr("claimsEngine");

    function setUp() public {
        backstop = new LoricanBackstop(multisig);
        usdc = new ERC20Mock("USD Coin", "USDC", 6);
        usdt = new ERC20Mock("Tether USD", "USDT", 6);

        vm.prank(multisig);
        backstop.initialize(yieldManager, claimsEngine);
    }

    function test_deposit_ring1() public {
        uint256 amount = 100e6;
        usdc.mint(yieldManager, amount);
        vm.startPrank(yieldManager);
        usdc.approve(address(backstop), amount);
        backstop.deposit(1, address(usdc), amount);
        vm.stopPrank();

        assertEq(backstop.getBalance(1, address(usdc)), amount);
    }

    function test_deposit_differentTiersIsolated() public {
        usdc.mint(yieldManager, 300e6);
        vm.startPrank(yieldManager);
        usdc.approve(address(backstop), 300e6);
        backstop.deposit(1, address(usdc), 100e6);
        backstop.deposit(2, address(usdc), 100e6);
        backstop.deposit(3, address(usdc), 100e6);
        vm.stopPrank();

        assertEq(backstop.getBalance(1, address(usdc)), 100e6);
        assertEq(backstop.getBalance(2, address(usdc)), 100e6);
        assertEq(backstop.getBalance(3, address(usdc)), 100e6);
        assertEq(backstop.getTotalBackstop(address(usdc)), 300e6);
    }

    function test_debit_sendsTokens() public {
        address recipient = makeAddr("recipient");
        uint256 amount = 50e6;

        usdc.mint(yieldManager, amount);
        vm.startPrank(yieldManager);
        usdc.approve(address(backstop), amount);
        backstop.deposit(1, address(usdc), amount);
        vm.stopPrank();

        vm.prank(claimsEngine);
        backstop.debit(1, address(usdc), amount, recipient);

        assertEq(backstop.getBalance(1, address(usdc)), 0);
        assertEq(usdc.balanceOf(recipient), amount);
    }

    function test_debit_revertInsufficientBalance() public {
        vm.prank(claimsEngine);
        vm.expectRevert("Backstop: insufficient balance");
        backstop.debit(1, address(usdc), 1e6, makeAddr("r"));
    }

    function test_debit_ring1_doesNotAffectRing2() public {
        usdc.mint(yieldManager, 200e6);
        vm.startPrank(yieldManager);
        usdc.approve(address(backstop), 200e6);
        backstop.deposit(1, address(usdc), 100e6);
        backstop.deposit(2, address(usdc), 100e6);
        vm.stopPrank();

        vm.prank(claimsEngine);
        backstop.debit(1, address(usdc), 100e6, makeAddr("r"));

        assertEq(backstop.getBalance(1, address(usdc)), 0);
        assertEq(backstop.getBalance(2, address(usdc)), 100e6);
    }

    function test_deposit_revertNotYieldManager() public {
        vm.expectRevert("Backstop: not yieldManager");
        backstop.deposit(1, address(usdc), 100e6);
    }

    function test_debit_revertNotClaimsEngine() public {
        vm.expectRevert("Backstop: not claimsEngine");
        backstop.debit(1, address(usdc), 100e6, makeAddr("r"));
    }

    function test_initialize_revertAlreadyInitialized() public {
        vm.prank(multisig);
        vm.expectRevert("Backstop: already initialized");
        backstop.initialize(yieldManager, claimsEngine);
    }
}
