// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface ILoricanBackstop {
    event BackstopDeposited(uint8 indexed ringTier, address indexed asset, uint256 amount);
    event BackstopDebited(uint8 indexed ringTier, address indexed asset, uint256 amount, address indexed recipient);

    function deposit(uint8 ringTier, address asset, uint256 amount) external;
    function debit(uint8 ringTier, address asset, uint256 amount, address recipient) external;
    function getBalance(uint8 ringTier, address asset) external view returns (uint256);
    function getTotalBackstop(address asset) external view returns (uint256);
}
