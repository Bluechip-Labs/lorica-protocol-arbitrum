// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface ILoricanRegistry {
    struct UserPosition {
        address asset;
        uint256 principal;
        uint256 depositTimestamp;
        uint8 ringTier;
        bool active;
        bool hasClaimed;
    }

    event FounderAdded(address indexed founder);
    event FounderRemoved(address indexed founder);
    event PositionRegistered(address indexed user, address asset, uint256 amount, uint8 ringTier);
    event PositionClosed(address indexed user);

    function addFounder(address founder) external;
    function removeFounder(address founder) external;
    function registerPosition(address user, address asset, uint256 amount) external;
    function closePosition(address user) external;
    function markClaimed(address user) external;

    function getRingTier(uint256 amount) external pure returns (uint8);
    function getRingCap(uint8 ringTier) external pure returns (uint256);
    function isEligibleForClaim(address user) external view returns (bool);
    function isWithdrawable(address user) external view returns (bool);
    function getPosition(address user) external view returns (UserPosition memory);

    function isFounder(address user) external view returns (bool);
    function totalDeposited() external view returns (uint256);
    function GLOBAL_DEPOSIT_CAP() external view returns (uint256);
}
