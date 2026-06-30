// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ILoricanCore} from "../interfaces/ILoricanCore.sol";
import {ILoricanRegistry} from "../interfaces/ILoricanRegistry.sol";
import {ILoricanYieldManager} from "../interfaces/ILoricanYieldManager.sol";

interface IAavePool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode)
        external;
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
    function getReserveNormalizedIncome(address asset) external view returns (uint256);
}

/// @title LoricanCore
/// @notice Primary user-facing contract. Accepts deposits, routes them to Aave V3,
///         and handles withdrawals. The contract holds the aggregate aToken balance
///         for all users. Withdrawals go directly from Aave to the user, never
///         transiting through this contract (reduces attack surface).
contract LoricanCore is ILoricanCore, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // ─── State ────────────────────────────────────────────────────────────────

    IAavePool public aavePool;
    ILoricanRegistry public registry;
    ILoricanYieldManager public yieldManager;

    mapping(address => bool) public supportedAssets;
    mapping(address => address) public aTokenMapping; // underlying → aToken

    bool public depositsEnabled;
    address public multisig;

    // ─── Constructor ──────────────────────────────────────────────────────────

    constructor(
        address _aavePool,
        address _registry,
        address _yieldManager,
        address _multisig
    ) {
        require(_aavePool != address(0), "Core: zero aavePool");
        require(_registry != address(0), "Core: zero registry");
        require(_yieldManager != address(0), "Core: zero yieldManager");
        require(_multisig != address(0), "Core: zero multisig");
        aavePool = IAavePool(_aavePool);
        registry = ILoricanRegistry(_registry);
        yieldManager = ILoricanYieldManager(_yieldManager);
        multisig = _multisig;
        depositsEnabled = true;
    }

    // ─── Modifiers ────────────────────────────────────────────────────────────

    modifier onlyMultisig() {
        require(msg.sender == multisig, "Core: not multisig");
        _;
    }

    // ─── Admin ────────────────────────────────────────────────────────────────

    function setSupportedAsset(address asset, address aToken, bool supported) external onlyMultisig {
        require(asset != address(0), "Core: zero asset");
        require(aToken != address(0), "Core: zero aToken");
        supportedAssets[asset] = supported;
        aTokenMapping[asset] = aToken;
    }

    function setDepositsEnabled(bool enabled) external onlyMultisig {
        depositsEnabled = enabled;
    }

    function pause() external onlyMultisig {
        _pause();
    }

    function unpause() external onlyMultisig {
        _unpause();
    }

    // ─── User-Facing ──────────────────────────────────────────────────────────

    /// @notice Deposit USDC or USDT into the protocol. Requires two on-chain txs
    ///         from the user: approve this contract, then call deposit.
    function deposit(address asset, uint256 amount) external nonReentrant whenNotPaused {
        require(depositsEnabled, "Core: deposits disabled");
        require(supportedAssets[asset], "Core: unsupported asset");
        require(amount > 0, "Core: zero amount");
        require(amount <= registry.GLOBAL_DEPOSIT_CAP(), "Core: exceeds ring 3 cap");

        // Snapshot yield before position state changes.
        yieldManager.checkpoint(msg.sender);

        // Pull tokens from user.
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);

        // Approve Aave for exactly this amount (not unlimited).
        IERC20(asset).safeIncreaseAllowance(address(aavePool), amount);

        // Supply to Aave — aTokens accrue in this contract.
        aavePool.supply(asset, amount, address(this), 0);

        // Record position in registry.
        registry.registerPosition(msg.sender, asset, amount);

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(msg.sender);
        emit Deposited(msg.sender, asset, amount, pos.ringTier);
    }

    /// @notice Withdraw principal + premium reserve after the 30-day lock.
    ///         Principal is sent directly from Aave to the user.
    function withdraw() external nonReentrant {
        ILoricanRegistry.UserPosition memory pos = registry.getPosition(msg.sender);
        require(pos.active, "Core: no active position");
        require(registry.isWithdrawable(msg.sender), "Core: withdrawal locked");

        // Process final yield before closing position.
        yieldManager.checkpoint(msg.sender);

        // Send accumulated premium reserve to user.
        yieldManager.settlePremiumReserve(msg.sender);

        uint256 withdrawalAmount = pos.principal;

        // Verify this contract holds enough aTokens to cover withdrawal.
        address aToken = aTokenMapping[pos.asset];
        require(
            IERC20(aToken).balanceOf(address(this)) >= withdrawalAmount,
            "Core: insufficient aToken balance"
        );

        // Close position before external call (CEI pattern).
        registry.closePosition(msg.sender);

        // Withdraw from Aave directly to user — no stablecoins transit this contract.
        aavePool.withdraw(pos.asset, withdrawalAmount, msg.sender);

        emit Withdrawn(msg.sender, pos.asset, withdrawalAmount);
    }

    /// @notice Last-resort emergency exit. Pauses the contract and withdraws a
    ///         specific asset's full aToken balance to the multisig for manual
    ///         distribution per Registry records.
    function emergencyWithdraw(address asset) external onlyMultisig nonReentrant {
        _pause();

        address aToken = aTokenMapping[asset];
        require(aToken != address(0), "Core: unsupported asset");

        uint256 totalBalance = IERC20(aToken).balanceOf(address(this));

        uint256 withdrawn = 0;
        if (totalBalance > 0) {
            withdrawn = aavePool.withdraw(asset, totalBalance, multisig);
        }

        emit EmergencyWithdrawal(msg.sender, withdrawn);
    }
}
