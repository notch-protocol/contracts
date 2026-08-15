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

    /// @notice Binary logarithm of an integer, returned in WAD.
    /// @dev Full fractional precision, not the integer part alone. The volume
    ///      component is defined in Paper §3.2 as log(1+N)/log(1+N_ref); that
    ///      ratio is base-independent, so log2 is used on both sides.
    ///      An integer-only log2 makes the component a step function, flat
    ///      across each [2^k, 2^(k+1)) band — see test/FixedPointMath.t.sol.
    ///      Returns 0 for x < 2, since log2(1) = 0.
    function log2Wad(uint256 x) internal pure returns (uint256) {
        if (x < 2) return 0;

        // Integer part: n = floor(log2(x)).
        uint256 n = 0;
        uint256 v = x;
        while (v > 1) {
            v >>= 1;
            n++;
        }

        uint256 result = n * WAD;

        // Normalise into [1, 2) in WAD fixed point: z = x / 2^n.
        uint256 z = (x * WAD) >> n;

        // Fractional part by iterative squaring: at each step z is squared, and
        // a carry past 2.0 contributes the current binary place to the result.
        for (uint256 delta = WAD >> 1; delta != 0; delta >>= 1) {
            z = (z * z) / WAD;
            if (z >= 2 * WAD) {
                result += delta;
                z >>= 1;
            }
        }

        return result;
    }
}
