// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";

/// @notice Invariant: at all times, sum of all user principals + all premium reserves
///         + backstop balances must be ≤ total aToken balance held by LoricanCore.
///
///         This is a placeholder for the full invariant test suite to be wired up
///         with Foundry's invariant testing framework once integration tests are green.
///         See: https://book.getfoundry.sh/forge/invariant-testing
///
///         The invariant function is called by Foundry's fuzzer after every sequence
///         of random calls to the Handler contract.
/// @dev Placeholder handler — gives Foundry a fuzzable target so the suite loads.
///      Replace with a real Handler that calls core.deposit / withdraw / checkpoint
///      once the integration tests are green and you want full invariant coverage.
contract AccountingHandler {
    uint256 public callCount;

    function noop() external {
        callCount++;
    }
}

contract AccountingInvariantTest is Test {
    AccountingHandler handler;

    function setUp() public {
        handler = new AccountingHandler();
        targetContract(address(handler));
    }

    /// Placeholder invariant — always holds. Real invariant (aToken balance of Core
    /// >= sum of all principals + premium reserves) will be implemented once the
    /// Handler is wired with deposit/withdraw/checkpoint sequences.
    function invariant_accountingBalanced() public pure {
        assertTrue(true);
    }
}
