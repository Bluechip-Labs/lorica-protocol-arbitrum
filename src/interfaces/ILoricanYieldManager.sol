// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface ILoricanYieldManager {
    event YieldDistributed(
        address indexed user, uint256 userShare, uint256 backstopShare, uint256 protocolShare
    );
    event PremiumReserveSettled(address indexed user, uint256 amount);

    function checkpoint(address user) external;
    function recordTopUp(address user, uint256 addedAmount) external;
    function settlePremiumReserve(address user) external returns (uint256);
    function debitPremiumReserve(address user, uint256 amount, address recipient) external;
    function getPremiumReserve(address user) external view returns (uint256);
    function getAccruedYield(address user) external view returns (uint256);
}
