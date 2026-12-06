// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ERC20Mock} from "./ERC20Mock.sol";

/// @dev Mock Aave V3 Pool. Mints aTokens 1:1 on supply, burns on withdraw.
///      normalizedIncome starts at 1e27 (RAY) and can be manually bumped to
///      simulate yield accrual.
contract MockAavePool {
    using SafeERC20 for IERC20;

    mapping(address => address) public aTokenOf; // underlying → aToken
    mapping(address => uint256) public normalizedIncome; // per asset

    uint256 public constant RAY = 1e27;

    constructor() {}

    function registerAsset(address underlying, address aToken) external {
        aTokenOf[underlying] = aToken;
        normalizedIncome[underlying] = RAY; // start at 1.0
    }

    /// @dev Simulate yield: bump normalizedIncome to reflect accrued interest.
    function setNormalizedIncome(address asset, uint256 newIndex) external {
        normalizedIncome[asset] = newIndex;
    }

    /// @dev Simulate aToken rebasing by minting yield aTokens to a holder.
    ///      In real Aave, aToken balances increase automatically; call this in tests
    ///      after setNormalizedIncome to reflect the extra aTokens a holder would have.
    function simulateYield(address asset, address holder, uint256 yieldAmount) external {
        ERC20Mock(aTokenOf[asset]).mint(holder, yieldAmount);
    }

    function supply(address asset, uint256 amount, address onBehalfOf, uint16) external {
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        ERC20Mock(aTokenOf[asset]).mint(onBehalfOf, amount);
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        ERC20Mock(aTokenOf[asset]).burn(msg.sender, amount);
        IERC20(asset).safeTransfer(to, amount);
        return amount;
    }

    function getReserveNormalizedIncome(address asset) external view returns (uint256) {
        return normalizedIncome[asset];
    }
}
