// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ILoricanTreasury} from "../interfaces/ILoricanTreasury.sol";

/// @title LoricanTreasury
/// @notice Receives the 20% protocol share of yield. All withdrawals require
///         the Gnosis Safe multisig. Intentionally minimal for Founders Ring.
contract LoricanTreasury is ILoricanTreasury {
    using SafeERC20 for IERC20;

    address public multisig;

    constructor(address _multisig) {
        require(_multisig != address(0), "Treasury: zero multisig");
        multisig = _multisig;
    }

    modifier onlyMultisig() {
        require(msg.sender == multisig, "Treasury: not multisig");
        _;
    }

    function withdrawToMultisig(address asset, uint256 amount) external onlyMultisig {
        IERC20(asset).safeTransfer(multisig, amount);
        emit FundsWithdrawn(asset, amount, multisig);
    }

    function getBalance(address asset) external view returns (uint256) {
        return IERC20(asset).balanceOf(address(this));
    }
}
