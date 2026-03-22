// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FixedPointMath} from "../libraries/FixedPointMath.sol";

/// @title AssetScoreTracker — Per-asset predictor scoring
/// @notice Tracks EMA accuracy and Brier score per (predictor, asset) pair.
///         Same math as NotchScore but scoped per asset. Keeps NotchScore immutable.
contract AssetScoreTracker {
    using FixedPointMath for uint256;

    // ─── Constants ───────────────────────────────────────────────────

    uint256 public constant WAD = 1e18;
    uint256 public constant EMA_DECAY = 0.95e18;

    // ─── Types ───────────────────────────────────────────────────────

    struct AssetStats {
        uint64 totalResolved;
        uint64 totalCorrect;
        uint128 emaAccuracy;   // WAD
        uint256 brierSum;      // sum of (confidence_wad - outcome_wad)^2
    }

    struct AssetScoreView {
        uint64 accuracy;       // EMA accuracy, WAD
        uint64 calibration;    // 1 - avgBrier, WAD
    }

    // ─── State ───────────────────────────────────────────────────────

    address public immutable predictionEngine;

    /// @dev predictor => asset => stats
    mapping(address => mapping(bytes32 => AssetStats)) public assetStats;

    /// @dev predictor => list of asset hashes they have predictions for
    mapping(address => bytes32[]) internal _predictorAssets;

    /// @dev predictor => asset => whether already tracked in _predictorAssets
    mapping(address => mapping(bytes32 => bool)) internal _assetTracked;

    // ─── Events ──────────────────────────────────────────────────────

    event AssetScoreUpdated(
        address indexed predictor,
        bytes32 indexed asset,
        uint64 totalResolved,
        uint64 totalCorrect
    );

    // ─── Errors ──────────────────────────────────────────────────────

    error OnlyPredictionEngine();
    error NoPredictions();

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _predictionEngine) {
        predictionEngine = _predictionEngine;
    }

    // ─── Score Callback ──────────────────────────────────────────────

    /// @notice Called by PredictionEngine when a prediction resolves.
    /// @param predictor The predictor address
    /// @param asset The asset identifier (e.g., keccak256("ETH/USD"))
    /// @param correct Whether the prediction was correct
    /// @param confidence The predictor's stated confidence (1-99)
    function onPredictionResolved(
        address predictor,
        bytes32 asset,
        bool correct,
        uint8 confidence
    ) external {
        if (msg.sender != predictionEngine) revert OnlyPredictionEngine();

        // Track the asset for this predictor if new
        if (!_assetTracked[predictor][asset]) {
            _assetTracked[predictor][asset] = true;
            _predictorAssets[predictor].push(asset);
        }

        AssetStats storage s = assetStats[predictor][asset];
        s.totalResolved++;
        if (correct) s.totalCorrect++;

        uint256 outcome = correct ? WAD : 0;

        // 1. Update EMA accuracy
        if (s.totalResolved == 1) {
            s.emaAccuracy = uint128(outcome);
        } else {
            s.emaAccuracy = uint128(FixedPointMath.ema(s.emaAccuracy, outcome, EMA_DECAY));
        }

        // 2. Update Brier score (incremental)
        uint256 confidenceWad = uint256(confidence) * WAD / 100;
        uint256 sqDiff = FixedPointMath.squaredDiffWad(confidenceWad, outcome);
        s.brierSum += sqDiff;

        emit AssetScoreUpdated(predictor, asset, s.totalResolved, s.totalCorrect);
    }

    // ─── Views ───────────────────────────────────────────────────────

    /// @notice Composite per-asset score (simple weighted average of accuracy + calibration)
    /// @return score WAD-scaled composite score
    function getAssetScore(address predictor, bytes32 asset) public view returns (uint256 score) {
        AssetStats storage s = assetStats[predictor][asset];
        if (s.totalResolved == 0) return 0;

        AssetScoreView memory v = getAssetBreakdown(predictor, asset);

        // 60% accuracy + 40% calibration
        score = uint256(v.accuracy).mulWad(0.60e18) + uint256(v.calibration).mulWad(0.40e18);
    }

    /// @notice Full breakdown of per-asset scoring
    /// @return v AssetScoreView with accuracy and calibration
    function getAssetBreakdown(address predictor, bytes32 asset) public view returns (AssetScoreView memory v) {
        AssetStats storage s = assetStats[predictor][asset];
        if (s.totalResolved == 0) return AssetScoreView(0, 0);

        // Accuracy: EMA value
        v.accuracy = uint64(s.emaAccuracy);

        // Calibration: 1 - avgBrier
        uint256 avgBrier = s.brierSum / s.totalResolved;
        v.calibration = avgBrier >= WAD ? 0 : uint64(WAD - avgBrier);
    }

    /// @notice Returns the asset hash where a predictor has the highest composite score
    /// @return bestAsset The asset hash with the highest score
    function getBestAsset(address predictor) external view returns (bytes32 bestAsset) {
        bytes32[] storage assets = _predictorAssets[predictor];
        uint256 len = assets.length;
        if (len == 0) revert NoPredictions();

        uint256 bestScore = 0;
        for (uint256 i = 0; i < len; i++) {
            uint256 s = getAssetScore(predictor, assets[i]);
            if (s > bestScore) {
                bestScore = s;
                bestAsset = assets[i];
            }
        }
    }

    /// @notice Returns the number of distinct assets a predictor has been scored on
    function getPredictorAssetCount(address predictor) external view returns (uint256) {
        return _predictorAssets[predictor].length;
    }

    /// @notice Returns all asset hashes a predictor has been scored on
    function getPredictorAssets(address predictor) external view returns (bytes32[] memory) {
        return _predictorAssets[predictor];
    }
}
