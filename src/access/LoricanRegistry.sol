// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {ILoricanRegistry} from "../interfaces/ILoricanRegistry.sol";

/// @title LoricanRegistry
/// @notice Manages Founders Ring membership, ring tier assignments, eligibility
///         tracking, and global deposit cap enforcement.
contract LoricanRegistry is ILoricanRegistry {
    // ─── Constants ────────────────────────────────────────────────────────────

    uint256 public constant MAX_FOUNDERS = 10;
    uint256 public constant GLOBAL_DEPOSIT_CAP = 50_000e6;

    uint256 public constant RING_1_CAP = 1_000e6;
    uint256 public constant RING_2_CAP = 5_000e6;
    uint256 public constant RING_3_CAP = 15_000e6;

    uint256 public constant CLAIM_ELIGIBILITY_DELAY = 90 days;
    uint256 public constant WITHDRAWAL_LOCK = 30 days;

    // ─── State ────────────────────────────────────────────────────────────────

    address public multisig;

    mapping(address => bool) public isFounder;
    uint256 public founderCount;

    uint256 public totalDeposited;

    mapping(address => UserPosition) private _positions;

    /// @notice Contracts authorized to call position-management functions.
    mapping(address => bool) public authorizedCallers;

    // ─── Constructor ──────────────────────────────────────────────────────────

    constructor(address _multisig) {
        require(_multisig != address(0), "Registry: zero multisig");
        multisig = _multisig;
    }

    // ─── Modifiers ────────────────────────────────────────────────────────────

    modifier onlyMultisig() {
        require(msg.sender == multisig, "Registry: not multisig");
        _;
    }

    modifier onlyAuthorized() {
        require(authorizedCallers[msg.sender], "Registry: not authorized");
        _;
    }

    // ─── Admin ────────────────────────────────────────────────────────────────

    function setAuthorizedCaller(address caller, bool authorized) external onlyMultisig {
        authorizedCallers[caller] = authorized;
    }

    function addFounder(address founder) external onlyMultisig {
        require(!isFounder[founder], "Registry: already founder");
        require(founderCount < MAX_FOUNDERS, "Registry: founders full");
        isFounder[founder] = true;
        founderCount++;
        emit FounderAdded(founder);
    }

    function removeFounder(address founder) external onlyMultisig {
        require(isFounder[founder], "Registry: not founder");
        require(!_positions[founder].active, "Registry: founder has active position");
        isFounder[founder] = false;
        founderCount--;
        emit FounderRemoved(founder);
    }

    // ─── Position Management (authorized callers only) ────────────────────────

    function registerPosition(address user, address asset, uint256 amount) external onlyAuthorized {
        require(isFounder[user], "Registry: not a founder");
        require(!_positions[user].active, "Registry: position already active");
        require(amount > 0, "Registry: zero amount");
        require(amount <= RING_3_CAP, "Registry: exceeds ring 3 cap");
        require(totalDeposited + amount <= GLOBAL_DEPOSIT_CAP, "Registry: global cap exceeded");

        uint8 tier = getRingTier(amount);

        _positions[user] = UserPosition({
            asset: asset,
            principal: amount,
            depositTimestamp: block.timestamp,
            ringTier: tier,
            active: true,
            hasClaimed: false
        });

        totalDeposited += amount;
        emit PositionRegistered(user, asset, amount, tier);
    }

    function closePosition(address user) external onlyAuthorized {
        UserPosition storage pos = _positions[user];
        require(pos.active, "Registry: no active position");
        totalDeposited -= pos.principal;
        pos.active = false;
        emit PositionClosed(user);
    }

    function markClaimed(address user) external onlyAuthorized {
        require(_positions[user].active, "Registry: no active position");
        _positions[user].hasClaimed = true;
    }

    // ─── View Functions ───────────────────────────────────────────────────────

    function getRingTier(uint256 amount) public pure returns (uint8) {
        require(amount > 0, "Registry: zero amount");
        require(amount <= RING_3_CAP, "Registry: exceeds ring 3 cap");
        if (amount <= RING_1_CAP) return 1;
        if (amount <= RING_2_CAP) return 2;
        return 3;
    }

    function getRingCap(uint8 ringTier) public pure returns (uint256) {
        if (ringTier == 1) return RING_1_CAP;
        if (ringTier == 2) return RING_2_CAP;
        if (ringTier == 3) return RING_3_CAP;
        revert("Registry: invalid ring tier");
    }

    function isEligibleForClaim(address user) external view returns (bool) {
        UserPosition storage pos = _positions[user];
        if (!pos.active) return false;
        if (pos.hasClaimed) return false;
        return block.timestamp >= pos.depositTimestamp + CLAIM_ELIGIBILITY_DELAY;
    }

    function isWithdrawable(address user) external view returns (bool) {
        UserPosition storage pos = _positions[user];
        if (!pos.active) return false;
        return block.timestamp >= pos.depositTimestamp + WITHDRAWAL_LOCK;
    }

    function getPosition(address user) external view returns (UserPosition memory) {
        return _positions[user];
    }
}
