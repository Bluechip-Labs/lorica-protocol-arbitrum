// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

interface ILoricanClaimsEngine {
    struct DepegEvent {
        address asset;
        uint256 reportedAt;
        uint256 confirmedAt;
        int256 priceAtReport;
        int256 priceAtConfirmation;
        bool active;
        bool resolved;
    }

    event DepegReported(uint256 indexed eventId, address indexed asset, int256 price);
    event DepegConfirmed(uint256 indexed eventId, address indexed asset, int256 price);
    event DepegRecovered(uint256 indexed eventId, address indexed asset);
    event ClaimPaid(
        address indexed user,
        uint256 indexed eventId,
        uint256 fromReserve,
        uint256 fromBackstop,
        uint256 shortfall
    );
    event EventResolved(uint256 indexed eventId);

    function reportDepeg(address asset) external;
    function confirmDepeg(uint256 eventId) external;
    function submitClaim(uint256 eventId) external;
    function resolveEvent(uint256 eventId) external;

    function currentEventId() external view returns (uint256);
    function getDepegEvent(uint256 eventId) external view returns (DepegEvent memory);
}
