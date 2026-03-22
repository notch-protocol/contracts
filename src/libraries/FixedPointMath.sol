// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title FixedPointMath — 18-decimal fixed point arithmetic for scoring
/// @notice All values use 1e18 = 1.0 representation
library FixedPointMath {
    uint256 internal constant WAD = 1e18;

    /// @notice Multiply two WAD values: (a * b) / WAD
    function mulWad(uint256 a, uint256 b) internal pure returns (uint256) {
        return (a * b) / WAD;
    }

    /// @notice Divide two WAD values: (a * WAD) / b
    function divWad(uint256 a, uint256 b) internal pure returns (uint256) {
        return (a * WAD) / b;
    }

    /// @notice Compute EMA: decay * previous + (1 - decay) * current
    /// @param previous Previous EMA value (WAD)
    /// @param current New observation (WAD, either 0 or 1e18)
    /// @param decay Decay factor (WAD, e.g., 0.95e18)
    function ema(uint256 previous, uint256 current, uint256 decay) internal pure returns (uint256) {
        return mulWad(decay, previous) + mulWad(WAD - decay, current);
    }

    /// @notice Compute (a - b)^2 in WAD space. Handles a < b.
    function squaredDiffWad(uint256 a, uint256 b) internal pure returns (uint256) {
        uint256 diff = a > b ? a - b : b - a;
        return mulWad(diff, diff);
    }

    /// @notice Approximate log2 in WAD (integer part only, scaled)
    /// @dev Uses bit-counting. Sufficient for volume scoring.
    function log2Wad(uint256 x) internal pure returns (uint256) {
        if (x == 0) return 0;
        uint256 result = 0;
        uint256 n = x;
        while (n > 1) {
            n >>= 1;
            result++;
        }
        return result * WAD;
    }
}
