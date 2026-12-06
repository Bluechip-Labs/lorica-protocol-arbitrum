// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ILoricanYieldManager} from "../interfaces/ILoricanYieldManager.sol";
import {ILoricanRegistry} from "../interfaces/ILoricanRegistry.sol";
import {ILoricanBackstop} from "../interfaces/ILoricanBackstop.sol";
import {LoricanMath} from "../libraries/LoricanMath.sol";

/// @dev Minimal interface for the Aave V3 L2Pool functions we call.
interface IAavePool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode)
        external;
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
    function getReserveNormalizedIncome(address asset) external view returns (uint256);
}

/// @title LoricanYieldManager
/// @notice Tracks per-user yield accrual via Aave's normalized income index and
///         executes the 40% / 40% / 20% split on each checkpoint.
///
///         checkpoint() is permissionless — keeper bots or the protocol itself
///         can call it for any user at any time.
contract LoricanYieldManager is ILoricanYieldManager, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using LoricanMath for uint256;

    // ─── Constants ────────────────────────────────────────────────────────────

    uint256 public constant USER_SPLIT = 4000;
    uint256 public constant BACKSTOP_SPLIT = 4000;
    // PROTOCOL_SPLIT is the remainder (10000 - USER_SPLIT - BACKSTOP_SPLIT = 2000)

    // ─── State ────────────────────────────────────────────────────────────────

    IAavePool public aavePool;
    ILoricanRegistry public registry;
    ILoricanBackstop public backstop;
    address public treasury;
    address public core;          // LoricanCore — calls settlePremiumReserve
    address public claimsEngine;  // ClaimsEngine — calls debitPremiumReserve

    // Last recorded normalizedIncome index per user (ray, 27 decimals)
    mapping(address => uint256) public userYieldIndex;

    // Aave normalizedIncome index at the time the position was opened (ray, 27 decimals).
    // Fixed for the life of the position; used as the denominator in yield accrual so
    // that yield is measured against the user's actual scaled aToken balance. See
    // LoricanMath.calcYield for why dividing by this (not RAY) is required for solvency.
    mapping(address => uint256) public depositIndex;

    // Accumulated premium reserve per user (in 6-decimal stablecoin units)
    mapping(address => uint256) public premiumReserve;

    address public multisig;
    address public initialAdmin;

    // ─── Constructor ──────────────────────────────────────────────────────────

    constructor(
        address _aavePool,
        address _registry,
        address _backstop,
        address _treasury,
        address _multisig
    ) {
        require(_aavePool != address(0), "YM: zero aavePool");
        require(_registry != address(0), "YM: zero registry");
        require(_backstop != address(0), "YM: zero backstop");
        require(_treasury != address(0), "YM: zero treasury");
        require(_multisig != address(0), "YM: zero multisig");
        aavePool = IAavePool(_aavePool);
        registry = ILoricanRegistry(_registry);
        backstop = ILoricanBackstop(_backstop);
        treasury = _treasury;
        multisig = _multisig;
        initialAdmin = tx.origin;
    }

    function _isAdmin() internal view {
        require(
            msg.sender == multisig || (initialAdmin != address(0) && msg.sender == initialAdmin),
            "YM: not authorized admin"
        );
    }

    function setCore(address _core) external {
        _isAdmin();
        require(core == address(0), "YM: core already set");
        require(_core != address(0), "YM: zero core");
        core = _core;
    }

    function setClaimsEngine(address _claimsEngine) external {
        _isAdmin();
        require(claimsEngine == address(0), "YM: claimsEngine already set");
        require(_claimsEngine != address(0), "YM: zero claimsEngine");
        claimsEngine = _claimsEngine;
    }

    // ─── Permissionless Checkpoint ────────────────────────────────────────────

    /// @notice Snapshots accrued yield for a user and distributes it 40/40/20.
    ///         Safe to call for any user at any time; no-ops if no active position.
    function checkpoint(address user) external nonReentrant {
        _checkpoint(user);
    }

    function _checkpoint(address user) internal {
        ILoricanRegistry.UserPosition memory pos = registry.getPosition(user);
        if (!pos.active) return;

        uint256 currentIndex = aavePool.getReserveNormalizedIncome(pos.asset);

        if (userYieldIndex[user] == 0) {
            // First checkpoint — record both the last-seen index and the (permanent)
            // deposit-time index, then return. Nothing to distribute yet.
            userYieldIndex[user] = currentIndex;
            depositIndex[user] = currentIndex;
            return;
        }

        uint256 yieldAmount =
            LoricanMath.calcYield(pos.principal, currentIndex, userYieldIndex[user], depositIndex[user]);
        if (yieldAmount == 0) {
            userYieldIndex[user] = currentIndex;
            return;
        }

        uint256 userShare = (yieldAmount * USER_SPLIT) / 10_000;
        uint256 backstopShare = (yieldAmount * BACKSTOP_SPLIT) / 10_000;
        // Remainder goes to protocol — captures all rounding dust so no deficit can accumulate.
        uint256 protocolShare = yieldAmount - userShare - backstopShare;

        // Credit premium reserve — userShare stays in Aave as aTokens held by Core.
        premiumReserve[user] += userShare;

        // For backstop and protocol shares: pull their aTokens from Core to here,
        // then withdraw underlying from Aave. Core pre-approves this contract in
        // setSupportedAsset(), so the transferFrom is always authorised.
        uint256 toWithdraw = backstopShare + protocolShare;
        if (toWithdraw > 0) {
            address aToken = aTokenMapping[pos.asset];
            IERC20(aToken).safeTransferFrom(core, address(this), toWithdraw);

            if (backstopShare > 0) {
                aavePool.withdraw(pos.asset, backstopShare, address(this));
                IERC20(pos.asset).safeIncreaseAllowance(address(backstop), backstopShare);
                backstop.deposit(pos.ringTier, pos.asset, backstopShare);
            }

            if (protocolShare > 0) {
                aavePool.withdraw(pos.asset, protocolShare, treasury);
            }
        }

        userYieldIndex[user] = currentIndex;
        emit YieldDistributed(user, userShare, backstopShare, protocolShare);
    }

    /// @notice Called by Core during a top-up. First distributes all yield accrued on the
    ///         existing principal at the OLD deposit index, then blends the deposit index so
    ///         the added funds accrue yield only from the current index forward. Must be
    ///         invoked BEFORE the registry principal is increased, so it reads the old
    ///         principal here.
    function recordTopUp(address user, uint256 addedAmount) external nonReentrant {
        require(msg.sender == core, "YM: not core");
        require(addedAmount > 0, "YM: zero amount");

        // Settle existing yield at the old index first — otherwise undistributed yield would
        // be silently re-based onto the blended index and misattributed.
        _checkpoint(user);

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(user);
        require(pos.active, "YM: no active position");

        uint256 currentIndex = aavePool.getReserveNormalizedIncome(pos.asset);

        // pos.principal is still the OLD principal (registry not yet updated). Blend so the
        // combined scaled balance is preserved; see LoricanMath.blendDepositIndex.
        depositIndex[user] =
            LoricanMath.blendDepositIndex(pos.principal, depositIndex[user], addedAmount, currentIndex);
        userYieldIndex[user] = currentIndex;
    }

    // ─── Premium Reserve Settlement ───────────────────────────────────────────

    /// @notice Called by LoricanCore during withdrawal. Withdraws the user's
    ///         accumulated premium reserve from Aave and sends it to the user.
    function settlePremiumReserve(address user) external nonReentrant returns (uint256 amount) {
        require(msg.sender == core, "YM: not core");

        // This is the position-closing hook (Core calls it during withdraw). Clear the
        // yield-tracking indices so that if this user opens a NEW position later, its first
        // checkpoint re-initializes cleanly. Without this reset, a re-deposit would measure
        // yield across the index gap accumulated while the user held no position, distributing
        // a large spurious "yield" and draining Core. Must run even when the reserve is 0,
        // so it precedes the early return below.
        userYieldIndex[user] = 0;
        depositIndex[user] = 0;

        amount = premiumReserve[user];
        if (amount == 0) return 0;

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(user);

        premiumReserve[user] = 0;
        // Pull aTokens from Core, then withdraw underlying to user.
        IERC20(aTokenMapping[pos.asset]).safeTransferFrom(core, address(this), amount);
        aavePool.withdraw(pos.asset, amount, user);
        emit PremiumReserveSettled(user, amount);
    }

    /// @notice Called by ClaimsEngine to pay out part of a user's premium reserve.
    function debitPremiumReserve(address user, uint256 amount, address recipient)
        external
        nonReentrant
    {
        require(msg.sender == claimsEngine, "YM: not claimsEngine");
        require(premiumReserve[user] >= amount, "YM: insufficient reserve");

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(user);

        premiumReserve[user] -= amount;
        // Pull aTokens from Core, then withdraw underlying to recipient.
        IERC20(aTokenMapping[pos.asset]).safeTransferFrom(core, address(this), amount);
        aavePool.withdraw(pos.asset, amount, recipient);
        emit PremiumReserveSettled(user, amount);
    }

    // ─── View Functions ───────────────────────────────────────────────────────

    function getPremiumReserve(address user) external view returns (uint256) {
        return premiumReserve[user];
    }

    function getAccruedYield(address user) external view returns (uint256) {
        ILoricanRegistry.UserPosition memory pos = registry.getPosition(user);
        if (!pos.active || userYieldIndex[user] == 0) return 0;
        uint256 currentIndex = aavePool.getReserveNormalizedIncome(pos.asset);
        return LoricanMath.calcYield(pos.principal, currentIndex, userYieldIndex[user], depositIndex[user]);
    }

    /// @notice Accounting integrity check: total aToken balance held by core
    ///         should cover all principals + all premium reserves + backstop + treasury.
    ///         Callable by monitoring tools; never reverts on imbalance (just returns false).
    function checkAccountingIntegrity(
        address coreContract,
        address[] calldata users,
        address asset
    ) external view returns (bool balanced, uint256 aTokenBalance, uint256 totalLiabilities) {
        IERC20 aToken = IERC20(_getAToken(asset));
        aTokenBalance = aToken.balanceOf(coreContract);

        for (uint256 i = 0; i < users.length; i++) {
            ILoricanRegistry.UserPosition memory pos = registry.getPosition(users[i]);
            if (pos.active && pos.asset == asset) {
                totalLiabilities += pos.principal;
                totalLiabilities += premiumReserve[users[i]];
            }
        }

        balanced = aTokenBalance >= totalLiabilities;
    }

    // ─── Internal ─────────────────────────────────────────────────────────────

    /// @dev Maps underlying asset to its Aave aToken. Must be kept in sync with
    ///      the mappings set on LoricanCore.
    mapping(address => address) public aTokenMapping;

    function setATokenMapping(address asset, address aToken) external {
        _isAdmin();
        aTokenMapping[asset] = aToken;
    }

    function revokeInitialAdmin() external {
        _isAdmin();
        initialAdmin = address(0);
    }

    function _getAToken(address asset) internal view returns (address) {
        address aToken = aTokenMapping[asset];
        require(aToken != address(0), "YM: aToken not mapped");
        return aToken;
    }
}
