// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {INotchScore} from "../interfaces/INotchScore.sol";
import {FixedPointMath} from "../libraries/FixedPointMath.sol";

/// @title NotchScore — Immutable on-chain predictor scoring
/// @notice Computes composite score from accuracy (EMA), calibration (Brier),
///         consistency (variance), and volume (log-scaled count).
///         This contract is intentionally non-upgradeable — scoring math is a trust guarantee.
contract NotchScore is INotchScore {
    using FixedPointMath for uint256;

    // ─── Constants ───────────────────────────────────────────────────

    uint256 public constant WAD = 1e18;
    // Paper §3.2: α=0.40 calibration, β=0.25 accuracy, γ=0.20 volume, δ=0.15 consistency
    uint256 public constant CALIBRATION_WEIGHT = 0.40e18;
    uint256 public constant ACCURACY_WEIGHT = 0.25e18;
    uint256 public constant VOLUME_WEIGHT = 0.20e18;
    uint256 public constant CONSISTENCY_WEIGHT = 0.15e18;
    uint256 public constant EMA_DECAY = 0.95e18;

    // Volume scoring: log2(1 + N) / log2(1 + N_ref) — Paper §3.2: N_ref=500
    uint256 public constant MAX_VOLUME_CAP = 500;
    // log2(501) in WAD. Constant so the denominator costs no gas per update.
    uint256 public constant LOG2_VOLUME_CAP_WAD = 8968666793195208405;

    // ─── State ───────────────────────────────────────────────────────

    address public immutable predictionEngine;

    struct PredictorStats {
        uint64 totalResolved;
        uint64 totalCorrect;
        // EMA accuracy (WAD)
        uint128 emaAccuracy;
        // Brier score components (incremental)
        // brierSum = sum of (confidence_wad - outcome_wad)^2 for each prediction
        // brierScore = brierSum / totalResolved
        uint256 brierSum;
        // Consistency: track rolling accuracy variance via Welford's online algorithm
        // M2 = sum of squared deviations from running mean
        uint256 welfordMean;  // running mean of per-prediction outcomes (WAD)
        uint256 welfordM2;    // running sum of squared deviations (WAD^2, scaled)
    }

    mapping(address => PredictorStats) public stats;

    // ─── Events ──────────────────────────────────────────────────────

    event ScoreUpdated(
        address indexed predictor,
        uint256 composite,
        uint64 totalResolved,
        uint64 totalCorrect
    );

    // ─── Errors ──────────────────────────────────────────────────────

    error OnlyPredictionEngine();

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _predictionEngine) {
        predictionEngine = _predictionEngine;
    }

    // ─── Score Callback ──────────────────────────────────────────────

    /// @notice Called by PredictionEngine when a prediction resolves.
    /// @dev Updates all scoring components in O(1).
    function onPredictionResolved(
        address predictor,
        uint256, /* predictionId */
        bool correct,
        uint8 confidence
    ) external {
        if (msg.sender != predictionEngine) revert OnlyPredictionEngine();

        PredictorStats storage s = stats[predictor];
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
        // confidence is 1-99, convert to WAD (e.g., 78 → 0.78e18)
        uint256 confidenceWad = uint256(confidence) * WAD / 100;
        uint256 sqDiff = FixedPointMath.squaredDiffWad(confidenceWad, outcome);
        s.brierSum += sqDiff;

        // 3. Update Welford's for consistency (variance of per-prediction outcomes)
        uint256 n = s.totalResolved;
        if (n == 1) {
            s.welfordMean = outcome;
            s.welfordM2 = 0;
        } else {
            // delta = outcome - oldMean
            // newMean = oldMean + delta / n
            // delta2 = outcome - newMean
            // M2 = M2 + delta * delta2
            uint256 oldMean = s.welfordMean;
            uint256 delta;
            bool deltaPositive;
            if (outcome >= oldMean) {
                delta = outcome - oldMean;
                deltaPositive = true;
            } else {
                delta = oldMean - outcome;
                deltaPositive = false;
            }

            // newMean = oldMean ± delta/n
            uint256 deltaOverN = delta / n;
            uint256 newMean;
            if (deltaPositive) {
                newMean = oldMean + deltaOverN;
            } else {
                newMean = oldMean - deltaOverN;
            }

            // delta2 = outcome - newMean
            uint256 delta2;
            if (outcome >= newMean) {
                delta2 = outcome - newMean;
            } else {
                delta2 = newMean - outcome;
            }

            // M2 += delta * delta2 (both in WAD, product in WAD^2)
            // We keep M2 in WAD^2 and divide by WAD when computing variance
            s.welfordM2 += delta.mulWad(delta2);
            s.welfordMean = newMean;
        }

        emit ScoreUpdated(predictor, getScore(predictor), s.totalResolved, s.totalCorrect);
    }

    // ─── Score Computation ───────────────────────────────────────────

    /// @notice Composite Notch Score: weighted sum of accuracy, calibration, consistency, volume
    function getScore(address predictor) public view override returns (uint256) {
        PredictorStats storage s = stats[predictor];
        if (s.totalResolved == 0) return 0;

        Score memory breakdown = getScoreBreakdown(predictor);

        return ACCURACY_WEIGHT.mulWad(breakdown.accuracy)
            + CALIBRATION_WEIGHT.mulWad(breakdown.calibration)
            + CONSISTENCY_WEIGHT.mulWad(breakdown.consistency)
            + VOLUME_WEIGHT.mulWad(breakdown.volume);
    }

    /// @notice Full score breakdown
    function getScoreBreakdown(address predictor) public view override returns (Score memory) {
        PredictorStats storage s = stats[predictor];
        if (s.totalResolved == 0) {
            return Score(0, 0, 0, 0);
        }

        // Accuracy: EMA value
        uint64 accuracy = uint64(s.emaAccuracy);

        // Calibration: 1 - (brierSum / totalResolved)
        // brierSum is already in WAD, dividing by count gives average Brier
        uint256 avgBrier = s.brierSum / s.totalResolved;
        // Brier score ranges [0, WAD]. Calibration = 1 - Brier, clamped to [0, WAD]
        uint64 calibration = avgBrier >= WAD ? 0 : uint64(WAD - avgBrier);

        // Consistency: 1 / (1 + stddev)
        // variance = M2 / n (population variance)
        uint64 consistency;
        if (s.totalResolved <= 1) {
            consistency = uint64(WAD); // perfect consistency with 0-1 predictions
        } else {
            uint256 variance = s.welfordM2 / s.totalResolved;
            // stddev ≈ sqrt(variance). For binary outcomes variance ∈ [0, 0.25],
            // we use a simplified approximation: consistency = 1 / (1 + variance*4)
            // This maps: variance=0 → 1.0, variance=0.25 → 0.5
            uint256 scaledVariance = variance * 4;
            consistency = uint64(WAD.divWad(WAD + scaledVariance));
        }

        // Volume: log2(1 + N) / log2(1 + N_ref), N_ref = 500 — Paper §3.2.
        // The +1 and the fractional logarithm both matter: without them this
        // component is a step function that pays nothing between powers of two.
        uint256 logCount = FixedPointMath.log2Wad(1 + s.totalResolved);
        uint256 v = logCount.divWad(LOG2_VOLUME_CAP_WAD);
        uint64 volume = v > WAD ? uint64(WAD) : uint64(v);

        return Score(accuracy, calibration, consistency, volume);
    }

    /// @notice Total resolved predictions
    function getPredictionCount(address predictor) external view override returns (uint256) {
        return stats[predictor].totalResolved;
    }

    /// @notice Raw accuracy (totalCorrect / totalResolved) — not EMA
    function getRawAccuracy(address predictor) external view returns (uint256) {
        PredictorStats storage s = stats[predictor];
        if (s.totalResolved == 0) return 0;
        return uint256(s.totalCorrect).divWad(s.totalResolved);
    }

    /// @notice Brier score (lower = better calibrated)
    function getBrierScore(address predictor) external view returns (uint256) {
        PredictorStats storage s = stats[predictor];
        if (s.totalResolved == 0) return 0;
        return s.brierSum / s.totalResolved;
    }

    /// @notice Calibration = 1 - BrierScore. Paper §4.5 cross-protocol composability.
    function getCalibration(address predictor) external view override returns (uint256) {
        PredictorStats storage s = stats[predictor];
        if (s.totalResolved == 0) return 0;
        uint256 avgBrier = s.brierSum / s.totalResolved;
        return avgBrier >= WAD ? 0 : WAD - avgBrier;
    }

    /// @notice Check if predictor has any resolved predictions. Paper §4.5.
    function isActive(address predictor) external view override returns (bool) {
        return stats[predictor].totalResolved > 0;
    }
}
