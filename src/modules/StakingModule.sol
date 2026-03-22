// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title StakingModule — Predictors stake $NOTCH to commit predictions
/// @notice Manages staking, unstaking (with 7-day cooldown), eligibility checks,
///         and slashing for bad actors (commit without reveal).
contract StakingModule is Ownable {
    using SafeERC20 for IERC20;

    // ─── Constants ───────────────────────────────────────────────────

    uint256 public constant COOLDOWN_PERIOD = 7 days;

    // ─── State ───────────────────────────────────────────────────────

    IERC20 public immutable notchToken;
    address public predictionEngine;
    address public treasury;
    uint256 public minStakeToPredict = 100 * 1e18; // 100 $NOTCH

    struct StakeInfo {
        uint256 staked;
        uint256 unstakeRequestAmount;
        uint256 unstakeRequestTime; // 0 = no pending unstake
    }

    mapping(address => StakeInfo) public stakes;

    // ─── Events ──────────────────────────────────────────────────────

    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);
    event Slashed(address indexed predictor, uint256 amount, address indexed treasury);

    // ─── Errors ──────────────────────────────────────────────────────

    error ZeroAmount();
    error InsufficientStake(uint256 available, uint256 requested);
    error CooldownNotElapsed(uint256 readyAt, uint256 current);
    error NoUnstakeRequest();
    error OnlyPredictionEngine();
    error ZeroAddress();

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _notchToken, address _predictionEngine, address _treasury) Ownable(msg.sender) {
        if (_notchToken == address(0)) revert ZeroAddress();
        if (_treasury == address(0)) revert ZeroAddress();

        notchToken = IERC20(_notchToken);
        predictionEngine = _predictionEngine;
        treasury = _treasury;
    }

    // ─── Staking ─────────────────────────────────────────────────────

    /// @notice Stake $NOTCH tokens. Caller must have approved this contract.
    /// @param amount Amount of $NOTCH to stake
    function stake(uint256 amount) external {
        if (amount == 0) revert ZeroAmount();

        stakes[msg.sender].staked += amount;
        notchToken.safeTransferFrom(msg.sender, address(this), amount);

        emit Staked(msg.sender, amount);
    }

    /// @notice Request unstake. Tokens are released after the cooldown period.
    ///         Calling again overwrites the previous unstake request.
    /// @param amount Amount of $NOTCH to unstake
    function requestUnstake(uint256 amount) external {
        if (amount == 0) revert ZeroAmount();

        StakeInfo storage info = stakes[msg.sender];
        if (info.staked < amount) {
            revert InsufficientStake(info.staked, amount);
        }

        info.unstakeRequestAmount = amount;
        info.unstakeRequestTime = block.timestamp;
    }

    /// @notice Complete the unstake after the cooldown has elapsed.
    function unstake() external {
        StakeInfo storage info = stakes[msg.sender];
        if (info.unstakeRequestTime == 0) revert NoUnstakeRequest();

        uint256 readyAt = info.unstakeRequestTime + COOLDOWN_PERIOD;
        if (block.timestamp < readyAt) {
            revert CooldownNotElapsed(readyAt, block.timestamp);
        }

        uint256 amount = info.unstakeRequestAmount;

        // Clamp to actual staked in case of slashing between request and completion
        if (amount > info.staked) {
            amount = info.staked;
        }

        info.staked -= amount;
        info.unstakeRequestAmount = 0;
        info.unstakeRequestTime = 0;

        notchToken.safeTransfer(msg.sender, amount);

        emit Unstaked(msg.sender, amount);
    }

    // ─── Slashing ────────────────────────────────────────────────────

    /// @notice Slash a predictor's stake. Only callable by PredictionEngine.
    /// @param predictor The predictor to slash
    /// @param amount Amount to slash
    function slash(address predictor, uint256 amount) external {
        if (msg.sender != predictionEngine) revert OnlyPredictionEngine();
        if (amount == 0) revert ZeroAmount();

        StakeInfo storage info = stakes[predictor];

        // Clamp to available stake
        uint256 slashAmount = amount > info.staked ? info.staked : amount;
        if (slashAmount == 0) return;

        info.staked -= slashAmount;

        // Send slashed tokens to treasury
        notchToken.safeTransfer(treasury, slashAmount);

        emit Slashed(predictor, slashAmount, treasury);
    }

    // ─── Views ───────────────────────────────────────────────────────

    /// @notice Returns the staked amount for an address
    function getStake(address user) external view returns (uint256) {
        return stakes[user].staked;
    }

    /// @notice Returns true if the user has staked >= minStakeToPredict
    function isEligibleToPredict(address user) external view returns (bool) {
        return stakes[user].staked >= minStakeToPredict;
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function setMinStakeToPredict(uint256 _min) external onlyOwner {
        minStakeToPredict = _min;
    }

    function setPredictionEngine(address _engine) external onlyOwner {
        predictionEngine = _engine;
    }

    function setTreasury(address _treasury) external onlyOwner {
        if (_treasury == address(0)) revert ZeroAddress();
        treasury = _treasury;
    }
}
