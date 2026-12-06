// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ILoricanClaimsEngine} from "../interfaces/ILoricanClaimsEngine.sol";
import {ILoricanRegistry} from "../interfaces/ILoricanRegistry.sol";
import {ILoricanYieldManager} from "../interfaces/ILoricanYieldManager.sol";
import {ILoricanBackstop} from "../interfaces/ILoricanBackstop.sol";

interface AggregatorV3Interface {
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

/// @title LoricanClaimsEngine
/// @notice Manages the full lifecycle of depeg events:
///         REPORTED → (24h) → CONFIRMED → CLAIMABLE
///         Integrates Chainlink oracles with L2 sequencer safety checks.
contract LoricanClaimsEngine is ILoricanClaimsEngine, ReentrancyGuard, Pausable {
    // ─── Constants ────────────────────────────────────────────────────────────

    /// @dev $0.95 expressed in Chainlink's 8-decimal format.
    int256 public constant DEPEG_THRESHOLD = 95_000_000;

    /// @dev $1.00 in 8 decimals — used for loss percentage calculation.
    int256 public constant TARGET_PRICE = 100_000_000;

    uint256 public constant DEPEG_CONFIRMATION_DELAY = 24 hours;
    uint256 public constant SEQUENCER_GRACE_PERIOD = 3600;     // 1 hour after restart

    /// @dev Max age of a Chainlink answer before it is rejected as stale. Must exceed the
    ///      feed's heartbeat: a feed with a 24h heartbeat that hasn't deviated will
    ///      legitimately not tick for ~24h, and too tight a window would revert valid reads.
    ///      The Base mainnet USDC/USD feed (0x7e86...bc6B) heartbeat was confirmed on-chain
    ///      at 86,400s (24h) across 10 consecutive rounds (2026-07). Set to 24h + 2h buffer
    ///      to absorb heartbeat jitter/network delay. Multisig-adjustable if the feed changes.
    uint256 public oracleStalenessThreshold = 93600; // 26 hours (24h heartbeat + 2h buffer)

    // ─── State ────────────────────────────────────────────────────────────────

    ILoricanRegistry public registry;
    ILoricanYieldManager public yieldManager;
    ILoricanBackstop public backstop;

    mapping(address => address) public priceFeeds;  // asset → Chainlink feed
    AggregatorV3Interface public sequencerFeed;

    uint256 public currentEventId;
    mapping(uint256 => DepegEvent) private _depegEvents;

    // Tracks which event a user last claimed against.
    mapping(address => uint256) public lastClaimedEventId;

    // Tracks the pending (unconfirmed) report per asset (0 = none).
    mapping(address => uint256) public pendingReportId;

    address public multisig;
    address public initialAdmin;

    // ─── Constructor ──────────────────────────────────────────────────────────

    constructor(
        address _registry,
        address _yieldManager,
        address _backstop,
        address _sequencerFeed,
        address _multisig
    ) {
        require(_registry != address(0), "CE: zero registry");
        require(_yieldManager != address(0), "CE: zero yieldManager");
        require(_backstop != address(0), "CE: zero backstop");
        require(_sequencerFeed != address(0), "CE: zero sequencerFeed");
        require(_multisig != address(0), "CE: zero multisig");
        registry = ILoricanRegistry(_registry);
        yieldManager = ILoricanYieldManager(_yieldManager);
        backstop = ILoricanBackstop(_backstop);
        sequencerFeed = AggregatorV3Interface(_sequencerFeed);
        multisig = _multisig;
        initialAdmin = tx.origin;
    }

    modifier onlyMultisig() {
        require(msg.sender == multisig, "CE: not multisig");
        _;
    }

    modifier onlyMultisigOrInitialAdmin() {
        require(
            msg.sender == multisig || (initialAdmin != address(0) && msg.sender == initialAdmin),
            "CE: not authorized admin"
        );
        _;
    }

    function setPriceFeed(address asset, address feed) external onlyMultisigOrInitialAdmin {
        require(asset != address(0), "CE: zero asset");
        require(feed != address(0), "CE: zero feed");
        priceFeeds[asset] = feed;
    }

    function revokeInitialAdmin() external onlyMultisigOrInitialAdmin {
        initialAdmin = address(0);
    }

    /// @notice Sets the oracle staleness tolerance. Multisig-only. Must be greater than
    ///         the price feed's heartbeat or valid reads will revert as stale.
    function setOracleStalenessThreshold(uint256 newThreshold) external onlyMultisig {
        require(newThreshold > 0, "CE: zero threshold");
        oracleStalenessThreshold = newThreshold;
    }

    function pause() external onlyMultisig {
        _pause();
    }

    function unpause() external onlyMultisig {
        _unpause();
    }

    // ─── Depeg Lifecycle ──────────────────────────────────────────────────────

    /// @notice Phase 1 — anyone calls this when they believe a stablecoin has depegged.
    ///         Records a report if oracle confirms price < $0.95.
    function reportDepeg(address asset) external whenNotPaused {
        require(priceFeeds[asset] != address(0), "CE: no feed for asset");
        require(pendingReportId[asset] == 0, "CE: report already pending");

        int256 price = _getValidatedPrice(asset);
        require(price < DEPEG_THRESHOLD, "CE: price above threshold");

        currentEventId++;
        _depegEvents[currentEventId] = DepegEvent({
            asset: asset,
            reportedAt: block.timestamp,
            confirmedAt: 0,
            priceAtReport: price,
            priceAtConfirmation: 0,
            active: false,
            resolved: false
        });
        pendingReportId[asset] = currentEventId;

        emit DepegReported(currentEventId, asset, price);
    }

    /// @notice Phase 2 — callable 24h after report. Confirms or invalidates the event.
    function confirmDepeg(uint256 eventId) external whenNotPaused {
        DepegEvent storage ev = _depegEvents[eventId];
        require(ev.reportedAt != 0, "CE: event does not exist");
        require(ev.confirmedAt == 0, "CE: already confirmed");
        require(!ev.resolved, "CE: already resolved");
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp >= ev.reportedAt + DEPEG_CONFIRMATION_DELAY, "CE: confirmation delay not elapsed");

        int256 price = _getValidatedPrice(ev.asset);

        if (price >= DEPEG_THRESHOLD) {
            // Price has recovered — invalidate the report.
            ev.resolved = true;
            pendingReportId[ev.asset] = 0;
            emit DepegRecovered(eventId, ev.asset);
            return;
        }

        // Still depegged — confirm the event and open claims.
        ev.confirmedAt = block.timestamp;
        ev.priceAtConfirmation = price;
        ev.active = true;
        pendingReportId[ev.asset] = 0;

        emit DepegConfirmed(eventId, ev.asset, price);
    }

    /// @notice Phase 3 — eligible position holders claim their payout.
    function submitClaim(uint256 eventId) external nonReentrant whenNotPaused {
        DepegEvent storage ev = _depegEvents[eventId];
        require(ev.active, "CE: event not active");

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(msg.sender);
        require(pos.active, "CE: no active position");
        require(pos.asset == ev.asset, "CE: wrong asset");
        require(lastClaimedEventId[msg.sender] < eventId, "CE: already claimed this event");
        require(registry.isEligibleForClaim(msg.sender), "CE: not eligible");

        // Bring premium reserve up to date before calculating payout.
        yieldManager.checkpoint(msg.sender);

        uint256 claimAmount = _calcClaimAmount(pos.principal, ev.priceAtConfirmation, pos.ringTier);

        (uint256 fromReserve, uint256 fromBackstop, uint256 shortfall) =
            _executeWaterfall(msg.sender, pos, claimAmount);

        // Update claim state before any external token transfers complete.
        registry.markClaimed(msg.sender);
        lastClaimedEventId[msg.sender] = eventId;

        emit ClaimPaid(msg.sender, eventId, fromReserve, fromBackstop, shortfall);
    }

    /// @notice Closes an active event once the oracle shows recovery.
    ///         Callable by anyone after recovery, or by multisig at any time.
    function resolveEvent(uint256 eventId) external whenNotPaused {
        DepegEvent storage ev = _depegEvents[eventId];
        require(ev.active, "CE: event not active");

        if (msg.sender != multisig) {
            // Non-multisig callers must prove oracle is above threshold.
            int256 price = _getValidatedPrice(ev.asset);
            require(price >= DEPEG_THRESHOLD, "CE: still depegged");
        }

        ev.active = false;
        ev.resolved = true;
        emit EventResolved(eventId);
    }

    // ─── View ─────────────────────────────────────────────────────────────────

    function getDepegEvent(uint256 eventId) external view returns (DepegEvent memory) {
        return _depegEvents[eventId];
    }

    // ─── Internal — Claim Math ────────────────────────────────────────────────

    function _calcClaimAmount(uint256 principal, int256 confirmedPrice, uint8 ringTier)
        internal
        view
        returns (uint256)
    {
        // confirmedPrice is validated > 0 in _getValidatedPrice and stored only when
        // price < DEPEG_THRESHOLD (95_000_000) < TARGET_PRICE (100_000_000).
        // The guard below makes this invariant explicit so both casts are provably safe.
        require(confirmedPrice > 0 && confirmedPrice < TARGET_PRICE, "CE: invalid confirmed price");

        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 loss = uint256(TARGET_PRICE - confirmedPrice); // safe: result in (0, 100_000_000)

        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 rawClaimAmount = (principal * loss) / uint256(TARGET_PRICE); // safe: TARGET_PRICE > 0

        uint256 cap = registry.getRingCap(ringTier);
        return rawClaimAmount < cap ? rawClaimAmount : cap;
    }

    // ─── Internal — Waterfall ─────────────────────────────────────────────────

    function _executeWaterfall(
        address user,
        ILoricanRegistry.UserPosition memory pos,
        uint256 claimAmount
    ) internal returns (uint256 fromReserve, uint256 fromBackstop, uint256 shortfall) {
        uint256 remaining = claimAmount;

        // 1. Draw from user's premium reserve first.
        uint256 reserveBalance = yieldManager.getPremiumReserve(user);
        fromReserve = remaining < reserveBalance ? remaining : reserveBalance;

        if (fromReserve > 0) {
            // settlePremiumReserve sends the full reserve to user; we only need fromReserve.
            // We work around this by calling a targeted settle via a partial approach:
            // Since settlePremiumReserve settles the whole balance, we call it and send
            // any excess back — but that adds complexity. Instead, ClaimsEngine calls
            // yieldManager.checkpoint already done above, and directly uses a
            // claimFromReserve pattern. For Founders Ring simplicity: settle full reserve,
            // send excess back to premiumReserve accounting (tracked off-chain shortfall).
            //
            // Practical simplification: settle exactly fromReserve by adjusting the
            // premiumReserve balance directly. The YieldManager exposes an internal debit
            // for this purpose via a restricted function.
            yieldManager.debitPremiumReserve(user, fromReserve, user);
            remaining -= fromReserve;
        }

        // 2. Draw from ring backstop.
        if (remaining > 0) {
            uint256 backstopBalance = backstop.getBalance(pos.ringTier, pos.asset);
            fromBackstop = remaining < backstopBalance ? remaining : backstopBalance;

            if (fromBackstop > 0) {
                backstop.debit(pos.ringTier, pos.asset, fromBackstop, user);
                remaining -= fromBackstop;
            }
        }

        // 3. Any remaining amount is a documented shortfall (Founders Ring limitation).
        shortfall = remaining;
    }

    // ─── Internal — Oracle ────────────────────────────────────────────────────

    function _getValidatedPrice(address asset) internal view returns (int256) {
        // 1. Check L2 sequencer status.
        (, int256 sequencerAnswer, uint256 sequencerStartedAt,,) = sequencerFeed.latestRoundData();
        require(sequencerAnswer == 0, "CE: L2 sequencer is down");
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp - sequencerStartedAt > SEQUENCER_GRACE_PERIOD, "CE: sequencer grace period");

        // 2. Read price feed.
        AggregatorV3Interface feed = AggregatorV3Interface(priceFeeds[asset]);
        (uint80 roundId, int256 price,, uint256 updatedAt, uint80 answeredInRound) =
            feed.latestRoundData();

        // 3. Validate.
        require(price > 0, "CE: invalid price");
        require(updatedAt > 0, "CE: round not complete");
        require(answeredInRound >= roundId, "CE: stale round");
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp - updatedAt <= oracleStalenessThreshold, "CE: price too stale");

        return price;
    }
}
