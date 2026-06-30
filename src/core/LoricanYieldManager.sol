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

    // Accumulated premium reserve per user (in 6-decimal stablecoin units)
    mapping(address => uint256) public premiumReserve;

    address public multisig;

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
    }

    function setCore(address _core) external {
        require(msg.sender == multisig, "YM: not multisig");
        require(core == address(0), "YM: core already set");
        require(_core != address(0), "YM: zero core");
        core = _core;
    }

    function setClaimsEngine(address _claimsEngine) external {
        require(msg.sender == multisig, "YM: not multisig");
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
            // First checkpoint — record index, nothing to distribute yet.
            userYieldIndex[user] = currentIndex;
            return;
        }

        uint256 yieldAmount = LoricanMath.calcYield(pos.principal, currentIndex, userYieldIndex[user]);
        if (yieldAmount == 0) {
            userYieldIndex[user] = currentIndex;
            return;
        }

        uint256 userShare = (yieldAmount * USER_SPLIT) / 10_000;
        uint256 backstopShare = (yieldAmount * BACKSTOP_SPLIT) / 10_000;
        // Remainder goes to protocol — captures all rounding dust so no deficit can accumulate.
        uint256 protocolShare = yieldAmount - userShare - backstopShare;

        // Credit premium reserve (stays in Aave as aTokens, tracked as a balance).
        premiumReserve[user] += userShare;

        // Withdraw backstopShare from Aave and send to backstop contract.
        if (backstopShare > 0) {
            aavePool.withdraw(pos.asset, backstopShare, address(this));
            IERC20(pos.asset).safeIncreaseAllowance(address(backstop), backstopShare);
            backstop.deposit(pos.ringTier, pos.asset, backstopShare);
        }

        // Withdraw protocolShare from Aave and send to treasury.
        if (protocolShare > 0) {
            aavePool.withdraw(pos.asset, protocolShare, treasury);
        }

        userYieldIndex[user] = currentIndex;
        emit YieldDistributed(user, userShare, backstopShare, protocolShare);
    }

    // ─── Premium Reserve Settlement ───────────────────────────────────────────

    /// @notice Called by LoricanCore during withdrawal. Withdraws the user's
    ///         accumulated premium reserve from Aave and sends it to the user.
    function settlePremiumReserve(address user) external nonReentrant returns (uint256 amount) {
        require(msg.sender == core, "YM: not core");
        amount = premiumReserve[user];
        if (amount == 0) return 0;

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(user);

        premiumReserve[user] = 0;
        // Withdraw from Aave directly to user — no tokens transit this contract.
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
        return LoricanMath.calcYield(pos.principal, currentIndex, userYieldIndex[user]);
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
        require(msg.sender == multisig, "YM: not multisig");
        aTokenMapping[asset] = aToken;
    }

    function _getAToken(address asset) internal view returns (address) {
        address aToken = aTokenMapping[asset];
        require(aToken != address(0), "YM: aToken not mapped");
        return aToken;
    }
}
