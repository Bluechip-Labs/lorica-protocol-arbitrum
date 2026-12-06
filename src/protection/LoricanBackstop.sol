// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ILoricanBackstop} from "../interfaces/ILoricanBackstop.sol";

/// @title LoricanBackstop
/// @notice Holds the shared backstop funds for each ring tier (1, 2, 3) per asset.
///         Only YieldManager can credit; only ClaimsEngine can debit.
contract LoricanBackstop is ILoricanBackstop {
    using SafeERC20 for IERC20;

    // backstopBalance[ringTier][asset] = balance in 6-decimal units
    mapping(uint8 => mapping(address => uint256)) public backstopBalance;

    address public yieldManager;
    address public claimsEngine;
    address public multisig;
    address public initialAdmin;

    bool private _initialized;

    constructor(address _multisig) {
        require(_multisig != address(0), "Backstop: zero multisig");
        multisig = _multisig;
        initialAdmin = tx.origin;
    }

    /// @notice Called once after deploying YieldManager and ClaimsEngine.
    function initialize(address _yieldManager, address _claimsEngine) external {
        require(msg.sender == multisig || (initialAdmin != address(0) && msg.sender == initialAdmin), "Backstop: not authorized");
        require(!_initialized, "Backstop: already initialized");
        require(_yieldManager != address(0), "Backstop: zero yieldManager");
        require(_claimsEngine != address(0), "Backstop: zero claimsEngine");
        yieldManager = _yieldManager;
        claimsEngine = _claimsEngine;
        _initialized = true;
    }

    function deposit(uint8 ringTier, address asset, uint256 amount) external {
        require(msg.sender == yieldManager, "Backstop: not yieldManager");
        require(ringTier >= 1 && ringTier <= 3, "Backstop: invalid tier");
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        backstopBalance[ringTier][asset] += amount;
        emit BackstopDeposited(ringTier, asset, amount);
    }

    function debit(uint8 ringTier, address asset, uint256 amount, address recipient) external {
        require(msg.sender == claimsEngine, "Backstop: not claimsEngine");
        require(backstopBalance[ringTier][asset] >= amount, "Backstop: insufficient balance");
        backstopBalance[ringTier][asset] -= amount;
        IERC20(asset).safeTransfer(recipient, amount);
        emit BackstopDebited(ringTier, asset, amount, recipient);
    }

    function getBalance(uint8 ringTier, address asset) external view returns (uint256) {
        return backstopBalance[ringTier][asset];
    }

    function getTotalBackstop(address asset) external view returns (uint256 total) {
        for (uint8 i = 1; i <= 3; i++) {
            total += backstopBalance[i][asset];
        }
    }
}
