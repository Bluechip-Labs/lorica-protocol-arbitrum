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
    address public initialAdmin;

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
        initialAdmin = tx.origin;
    }

    // ─── Modifiers ────────────────────────────────────────────────────────────

    modifier onlyMultisig() {
        require(msg.sender == multisig, "Core: not multisig");
        _;
    }

    modifier onlyMultisigOrInitialAdmin() {
        require(
            msg.sender == multisig || (initialAdmin != address(0) && msg.sender == initialAdmin),
            "Core: not authorized admin"
        );
        _;
    }

    // ─── Admin ────────────────────────────────────────────────────────────────

    function setSupportedAsset(address asset, address aToken, bool supported) external onlyMultisigOrInitialAdmin {
        require(asset != address(0), "Core: zero asset");
        require(aToken != address(0), "Core: zero aToken");
        supportedAssets[asset] = supported;
        aTokenMapping[asset] = aToken;
        if (supported) {
            // Pre-approve YieldManager to pull aTokens from this contract for yield
            // distribution. YieldManager is a trusted internal contract; unlimited
            // approval is intentional and mirrors how Aave integrations typically work.
            IERC20(aToken).safeIncreaseAllowance(address(yieldManager), type(uint256).max);
        }
    }

    function revokeInitialAdmin() external onlyMultisigOrInitialAdmin {
        initialAdmin = address(0);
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

        // Pull tokens from user.
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);

        // Approve Aave for exactly this amount (not unlimited).
        IERC20(asset).safeIncreaseAllowance(address(aavePool), amount);

        // Supply to Aave — aTokens accrue in this contract.
        aavePool.supply(asset, amount, address(this), 0);

        // Record position in registry.
        registry.registerPosition(msg.sender, asset, amount);

        // Checkpoint after registration so the yield index is snapshotted at deposit time.
        // This is the user's first interaction, so no yield is distributed — just records
        // the current normalizedIncome as their starting index.
        yieldManager.checkpoint(msg.sender);

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(msg.sender);
        emit Deposited(msg.sender, asset, amount, pos.ringTier);
    }

    /// @notice Add funds to an existing active position of the same asset. Requires the
    ///         two-tx approve-then-call pattern, like deposit(). The added funds enter Aave
    ///         at the current index and accrue yield only from now forward; the ring tier is
    ///         recomputed from the new total and the deposit clock is weighted-averaged.
    function topUp(address asset, uint256 amount) external nonReentrant whenNotPaused {
        require(depositsEnabled, "Core: deposits disabled");
        require(supportedAssets[asset], "Core: unsupported asset");
        require(amount > 0, "Core: zero amount");

        ILoricanRegistry.UserPosition memory pos = registry.getPosition(msg.sender);
        require(pos.active, "Core: no active position");
        require(pos.asset == asset, "Core: asset mismatch");

        // Pull tokens from user and supply to Aave — aTokens accrue in this contract.
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        IERC20(asset).safeIncreaseAllowance(address(aavePool), amount);
        aavePool.supply(asset, amount, address(this), 0);

        // Settle existing yield at the old index and blend the deposit index for the combined
        // position. Reads the OLD principal, so this MUST precede the registry update below.
        yieldManager.recordTopUp(msg.sender, amount);

        // Update principal / ring tier / weighted timestamp / global total (enforces caps;
        // a cap breach here reverts the whole tx, unwinding the Aave supply above).
        registry.topUpPosition(msg.sender, amount);

        ILoricanRegistry.UserPosition memory newPos = registry.getPosition(msg.sender);
        emit ToppedUp(msg.sender, asset, amount, newPos.principal, newPos.ringTier);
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
