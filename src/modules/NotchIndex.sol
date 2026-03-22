// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {INotchScore} from "../interfaces/INotchScore.sol";
import {FixedPointMath} from "../libraries/FixedPointMath.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title NotchIndex — Bundled top-N predictor indices
/// @notice Allows creation of weighted predictor indices, subscription-based access,
///         and automatic rebalancing based on live Notch Scores.
contract NotchIndex is Ownable {
    using FixedPointMath for uint256;

    // ─── Constants ───────────────────────────────────────────────────

    uint256 public constant WAD = 1e18;
    uint256 public constant MAX_PREDICTORS = 50;

    // ─── Types ───────────────────────────────────────────────────────

    struct Index {
        string name;
        address creator;
        address[] predictors;
        uint256[] weights;          // WAD-scaled, must sum to WAD
        uint256 subscriptionFee;    // flat fee in wei per subscription
        uint256 createdAt;
        bool active;
    }

    // ─── State ───────────────────────────────────────────────────────

    INotchScore public notchScore;

    uint256 public nextIndexId;    // starts at 1
    mapping(uint256 => Index) internal _indices;

    /// @dev indexId => subscriber => whether subscribed
    mapping(uint256 => mapping(address => bool)) public subscriptions;

    /// @dev indexId => total subscription revenue collected
    mapping(uint256 => uint256) public indexRevenue;

    // ─── Events ──────────────────────────────────────────────────────

    event IndexCreated(
        uint256 indexed indexId,
        string name,
        address indexed creator,
        address[] predictors,
        uint256[] weights
    );

    event IndexRebalanced(
        uint256 indexed indexId,
        uint256[] oldWeights,
        uint256[] newWeights
    );

    event IndexSubscribed(
        uint256 indexed indexId,
        address indexed subscriber,
        uint256 fee
    );

    // ─── Errors ──────────────────────────────────────────────────────

    error IndexNotFound();
    error IndexNotActive();
    error ArrayLengthMismatch();
    error EmptyIndex();
    error TooManyPredictors();
    error WeightsSumInvalid();
    error ZeroWeight();
    error InsufficientPayment();
    error AlreadySubscribed();
    error NoScoresToRebalance();
    error WithdrawFailed();

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _notchScore) Ownable(msg.sender) {
        notchScore = INotchScore(_notchScore);
    }

    // ─── Index Creation ──────────────────────────────────────────────

    /// @notice Create a new predictor index with specified weights
    /// @param name Human-readable name for the index
    /// @param predictors Array of predictor addresses
    /// @param weights Array of WAD-scaled weights (must sum to 1e18)
    /// @return indexId The newly created index ID
    function createIndex(
        string calldata name,
        address[] calldata predictors,
        uint256[] calldata weights
    ) external returns (uint256 indexId) {
        if (predictors.length == 0) revert EmptyIndex();
        if (predictors.length != weights.length) revert ArrayLengthMismatch();
        if (predictors.length > MAX_PREDICTORS) revert TooManyPredictors();

        // Validate weights sum to WAD
        uint256 weightSum = 0;
        for (uint256 i = 0; i < weights.length; i++) {
            if (weights[i] == 0) revert ZeroWeight();
            weightSum += weights[i];
        }
        if (weightSum != WAD) revert WeightsSumInvalid();

        indexId = ++nextIndexId;

        Index storage idx = _indices[indexId];
        idx.name = name;
        idx.creator = msg.sender;
        idx.predictors = predictors;
        idx.weights = weights;
        idx.createdAt = block.timestamp;
        idx.active = true;

        emit IndexCreated(indexId, name, msg.sender, predictors, weights);
    }

    // ─── Subscription ────────────────────────────────────────────────

    /// @notice Subscribe to an index by paying the subscription fee
    /// @param indexId The index to subscribe to
    function subscribeIndex(uint256 indexId) external payable {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();
        if (!idx.active) revert IndexNotActive();
        if (subscriptions[indexId][msg.sender]) revert AlreadySubscribed();
        if (msg.value < idx.subscriptionFee) revert InsufficientPayment();

        subscriptions[indexId][msg.sender] = true;
        indexRevenue[indexId] += msg.value;

        emit IndexSubscribed(indexId, msg.sender, msg.value);
    }

    // ─── Rebalance ───────────────────────────────────────────────────

    /// @notice Rebalance index weights proportionally to current Notch Scores
    /// @dev Reads live scores from the INotchScore contract and normalizes to WAD
    /// @param indexId The index to rebalance
    function rebalance(uint256 indexId) external {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();
        if (!idx.active) revert IndexNotActive();

        uint256 len = idx.predictors.length;
        uint256[] memory scores = new uint256[](len);
        uint256 totalScore = 0;

        for (uint256 i = 0; i < len; i++) {
            scores[i] = notchScore.getScore(idx.predictors[i]);
            totalScore += scores[i];
        }

        if (totalScore == 0) revert NoScoresToRebalance();

        uint256[] memory oldWeights = idx.weights;
        uint256[] memory newWeights = new uint256[](len);

        // Normalize scores to WAD weights
        // Handle rounding: assign remainder to last element
        uint256 assigned = 0;
        for (uint256 i = 0; i < len - 1; i++) {
            newWeights[i] = scores[i].divWad(totalScore);
            assigned += newWeights[i];
        }
        newWeights[len - 1] = WAD - assigned;

        idx.weights = newWeights;

        emit IndexRebalanced(indexId, oldWeights, newWeights);
    }

    // ─── Views ───────────────────────────────────────────────────────

    /// @notice Get the composition of an index
    /// @return predictors Array of predictor addresses
    /// @return weights Array of WAD-scaled weights
    function getIndexComposition(uint256 indexId)
        external
        view
        returns (address[] memory predictors, uint256[] memory weights)
    {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();
        return (idx.predictors, idx.weights);
    }

    /// @notice Get the weighted average Notch Score for an index
    /// @return score WAD-scaled weighted composite score
    function getIndexScore(uint256 indexId) external view returns (uint256 score) {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();

        for (uint256 i = 0; i < idx.predictors.length; i++) {
            uint256 predictorScore = notchScore.getScore(idx.predictors[i]);
            score += idx.weights[i].mulWad(predictorScore);
        }
    }

    /// @notice Get the full index metadata
    function getIndex(uint256 indexId) external view returns (
        string memory name,
        address creator,
        address[] memory predictors,
        uint256[] memory weights,
        uint256 subscriptionFee,
        uint256 createdAt,
        bool active
    ) {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();
        return (idx.name, idx.creator, idx.predictors, idx.weights, idx.subscriptionFee, idx.createdAt, idx.active);
    }

    // ─── Admin ───────────────────────────────────────────────────────

    /// @notice Set subscription fee for an index (only index creator)
    function setSubscriptionFee(uint256 indexId, uint256 fee) external {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();
        require(msg.sender == idx.creator, "only creator");
        idx.subscriptionFee = fee;
    }

    /// @notice Deactivate an index (only index creator)
    function deactivateIndex(uint256 indexId) external {
        Index storage idx = _indices[indexId];
        if (idx.createdAt == 0) revert IndexNotFound();
        require(msg.sender == idx.creator, "only creator");
        idx.active = false;
    }

    /// @notice Update the NotchScore contract reference (protocol owner only)
    function setNotchScore(address _notchScore) external onlyOwner {
        notchScore = INotchScore(_notchScore);
    }

    /// @notice Withdraw collected subscription fees (protocol owner)
    function withdrawFees(address to, uint256 amount) external onlyOwner {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert WithdrawFailed();
    }

    receive() external payable {}
}
