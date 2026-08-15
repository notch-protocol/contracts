// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title INotchScore — Predictor scoring interface
interface INotchScore {
    struct Score {
        uint64 accuracy;     // EMA accuracy, 18-decimal fixed point (0-1e18)
        uint64 calibration;  // 1 - BrierScore, 18-decimal (0-1e18)
        uint64 consistency;  // 1 / (1 + variance), 18-decimal (0-1e18)
        uint64 volume;       // log-scaled prediction count, 18-decimal (0-1e18)
    }

    /// @notice Get the composite Notch Score for a predictor
    /// @return composite Weighted composite score, 18-decimal (0-1e18)
    function getScore(address predictor) external view returns (uint256 composite);

    /// @notice Get the full score breakdown
    function getScoreBreakdown(address predictor) external view returns (Score memory);

    /// @notice Get total resolved predictions for a predictor
    function getPredictionCount(address predictor) external view returns (uint256);

    /// @notice Get calibration score (1 - Brier). Paper §4.5 cross-protocol composability.
    function getCalibration(address predictor) external view returns (uint256);

    /// @notice Check if predictor has any resolved predictions. Paper §4.5.
    function isActive(address predictor) external view returns (bool);
}
