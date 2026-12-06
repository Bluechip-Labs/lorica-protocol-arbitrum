// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface ILoricanCore {
    event Deposited(address indexed user, address indexed asset, uint256 amount, uint8 ringTier);
    event ToppedUp(address indexed user, address indexed asset, uint256 addedAmount, uint256 newPrincipal, uint8 newRingTier);
    event Withdrawn(address indexed user, address indexed asset, uint256 amount);
    event EmergencyWithdrawal(address indexed initiator, uint256 totalAmount);

    function deposit(address asset, uint256 amount) external;
    function topUp(address asset, uint256 amount) external;
    function withdraw() external;
    function emergencyWithdraw(address asset) external;

    function depositsEnabled() external view returns (bool);
    function supportedAssets(address asset) external view returns (bool);
}
