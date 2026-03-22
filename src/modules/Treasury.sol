// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Treasury — Fee collection + buyback-burn distribution for Notch Protocol
/// @notice Collects ETH fees from the NotchPassMarket and distributes them:
///         60% to buyback address, 25% to predictor rewards pool, 15% stays in treasury reserve.
contract Treasury is Ownable, ReentrancyGuard {
    // ─── Constants ───────────────────────────────────────────────────

    uint256 public constant BUYBACK_BPS = 6000;   // 60%
    uint256 public constant REWARDS_BPS = 2500;   // 25%
    uint256 public constant RESERVE_BPS = 1500;   // 15%
    uint256 public constant BPS_DENOMINATOR = 10_000;

    // ─── State ───────────────────────────────────────────────────────

    address public buybackAddress;
    address public rewardsPool;

    /// @notice Accumulated ETH pending distribution
    uint256 public pendingDistribution;

    /// @notice Treasury reserve (the 15% portion after distribute())
    uint256 public reserveBalance;

    // ─── Events ──────────────────────────────────────────────────────

    event FeesCollected(address indexed from, uint256 amount);
    event Distributed(uint256 toBuyback, uint256 toRewards, uint256 toReserve);
    event TreasuryWithdrawal(address indexed to, uint256 amount);

    // ─── Errors ──────────────────────────────────────────────────────

    error ZeroAddress();
    error NothingToDistribute();
    error InsufficientReserve(uint256 available, uint256 requested);
    error TransferFailed();
    error ZeroAmount();

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _buybackAddress, address _rewardsPool) Ownable(msg.sender) {
        if (_buybackAddress == address(0)) revert ZeroAddress();
        if (_rewardsPool == address(0)) revert ZeroAddress();

        buybackAddress = _buybackAddress;
        rewardsPool = _rewardsPool;
    }

    // ─── Receive ─────────────────────────────────────────────────────

    /// @notice Accept ETH fees directly (e.g., from NotchPassMarket.withdrawFees)
    receive() external payable {
        pendingDistribution += msg.value;
        emit FeesCollected(msg.sender, msg.value);
    }

    // ─── Fee Collection ──────────────────────────────────────────────

    /// @notice Called by NotchPassMarket (or anyone) to send fees explicitly.
    ///         Equivalent to sending ETH directly but with explicit accounting.
    /// @param amount The amount of ETH being contributed (must match msg.value)
    function collectFromMarket(uint256 amount) external payable {
        require(msg.value == amount, "Treasury: value mismatch");
        pendingDistribution += amount;
        emit FeesCollected(msg.sender, amount);
    }

    // ─── Distribution ────────────────────────────────────────────────

    /// @notice Distribute accumulated ETH: 60% buyback, 25% rewards, 15% reserve
    function distribute() external nonReentrant {
        uint256 total = pendingDistribution;
        if (total == 0) revert NothingToDistribute();

        pendingDistribution = 0;

        uint256 toBuyback = (total * BUYBACK_BPS) / BPS_DENOMINATOR;
        uint256 toRewards = (total * REWARDS_BPS) / BPS_DENOMINATOR;
        uint256 toReserve = total - toBuyback - toRewards; // remainder to avoid rounding dust

        reserveBalance += toReserve;

        // Transfer buyback portion
        (bool sentBuyback,) = buybackAddress.call{value: toBuyback}("");
        if (!sentBuyback) revert TransferFailed();

        // Transfer rewards portion
        (bool sentRewards,) = rewardsPool.call{value: toRewards}("");
        if (!sentRewards) revert TransferFailed();

        emit Distributed(toBuyback, toRewards, toReserve);
    }

    // ─── Withdrawals ─────────────────────────────────────────────────

    /// @notice Owner withdraws from the 15% treasury reserve
    /// @param amount Amount of ETH to withdraw
    function withdrawTreasury(uint256 amount) external onlyOwner nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (amount > reserveBalance) {
            revert InsufficientReserve(reserveBalance, amount);
        }

        reserveBalance -= amount;

        (bool sent,) = msg.sender.call{value: amount}("");
        if (!sent) revert TransferFailed();

        emit TreasuryWithdrawal(msg.sender, amount);
    }

    // ─── Admin ───────────────────────────────────────────────────────

    /// @notice Set the buyback address (where 60% goes, e.g., DEX router)
    function setBuybackAddress(address _buybackAddress) external onlyOwner {
        if (_buybackAddress == address(0)) revert ZeroAddress();
        buybackAddress = _buybackAddress;
    }

    /// @notice Set the rewards pool address (where 25% goes)
    function setRewardsPool(address _rewardsPool) external onlyOwner {
        if (_rewardsPool == address(0)) revert ZeroAddress();
        rewardsPool = _rewardsPool;
    }
}
