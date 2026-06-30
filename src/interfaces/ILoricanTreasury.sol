// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface ILoricanTreasury {
    event FundsWithdrawn(address indexed asset, uint256 amount, address indexed to);

    function withdrawToMultisig(address asset, uint256 amount) external;
    function getBalance(address asset) external view returns (uint256);
    function multisig() external view returns (address);
}
