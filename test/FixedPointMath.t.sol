// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {FixedPointMath} from "../src/libraries/FixedPointMath.sol";

/// @title Conformance tests for the volume component
/// @notice The Notch Score is defined twice: here in Solidity, and in the
///         Monte Carlo reference implementation that produces the paper's
///         figures (simulations/src/engine.rs). These vectors pin the Solidity
///         side to the reference so the two cannot drift again.
///
///         Reference: V(N) = log(1 + N) / log(1 + N_ref), N_ref = 500.
///         Expected values computed at 60 significant digits.
contract FixedPointMathTest is Test {
    using FixedPointMath for uint256;

    uint256 internal constant WAD = 1e18;
    uint256 internal constant LOG2_501 = 8968666793195208405;

    /// Absolute tolerance in WAD. The fixed-point squaring loop loses a few
    /// low-order digits relative to exact arithmetic.
    uint256 internal constant TOL = 1e6;

    function _assertClose(uint256 actual, uint256 expected, string memory what) internal pure {
        uint256 diff = actual > expected ? actual - expected : expected - actual;
        assertLe(diff, TOL, what);
    }

    // ─── log2Wad ─────────────────────────────────────────────────────

    function test_log2Wad_exactPowersOfTwo() public pure {
        assertEq(FixedPointMath.log2Wad(2), 1 * WAD, "log2(2)");
        assertEq(FixedPointMath.log2Wad(4), 2 * WAD, "log2(4)");
        assertEq(FixedPointMath.log2Wad(8), 3 * WAD, "log2(8)");
        assertEq(FixedPointMath.log2Wad(1024), 10 * WAD, "log2(1024)");
    }

    function test_log2Wad_degenerateInputs() public pure {
        assertEq(FixedPointMath.log2Wad(0), 0, "log2(0)");
        assertEq(FixedPointMath.log2Wad(1), 0, "log2(1)");
    }

    /// The fractional part is the whole point: an integer-only log2 returns
    /// 1e18 for every input in [2, 4).
    function test_log2Wad_hasFractionalPrecision() public pure {
        _assertClose(FixedPointMath.log2Wad(3), 1584962500721156181, "log2(3)");
        _assertClose(FixedPointMath.log2Wad(10), 3321928094887362347, "log2(10)");
        _assertClose(FixedPointMath.log2Wad(501), LOG2_501, "log2(501)");
        _assertClose(FixedPointMath.log2Wad(1000), 9965784284662087043, "log2(1000)");
    }

    function test_log2Wad_isStrictlyMonotonic() public pure {
        uint256 previous = 0;
        for (uint256 x = 2; x < 300; ++x) {
            uint256 current = FixedPointMath.log2Wad(x);
            assertGt(current, previous, "log2 must increase with x");
            previous = current;
        }
    }

    /// Regression: the previous bit-counting implementation was flat across
    /// each [2^k, 2^(k+1)) band, so a predictor earned nothing for predictions
    /// 65 through 127.
    function test_log2Wad_noFlatBandBetweenPowersOfTwo() public pure {
        assertGt(
            FixedPointMath.log2Wad(127),
            FixedPointMath.log2Wad(65),
            "volume must reward every prediction, not only powers of two"
        );
    }

    // ─── volume component ────────────────────────────────────────────

    function _volume(uint256 n) internal pure returns (uint256) {
        uint256 v = FixedPointMath.log2Wad(1 + n).divWad(LOG2_501);
        return v > WAD ? WAD : v;
    }

    /// Vectors from the reference implementation in simulations/src/engine.rs.
    function test_volume_matchesPaperReference() public pure {
        _assertClose(_volume(1), 111499292264791177, "V(1)");
        _assertClose(_volume(10), 385724177116499622, "V(10)");
        _assertClose(_volume(65), 673945666477933291, "V(65)");
        _assertClose(_volume(100), 742385868076130986, "V(100)");
        _assertClose(_volume(127), 780495045853538245, "V(127)");
        _assertClose(_volume(500), WAD, "V(500) = 1");
    }

    function test_volume_capsAtOne() public pure {
        // V(N_ref) is 1.0 exactly in real arithmetic; the fixed-point divide
        // lands a couple of wei short, which is why this one is a tolerance.
        _assertClose(_volume(500), WAD, "V(N_ref)");
        assertEq(_volume(1000), WAD, "V above N_ref is capped");
        assertEq(_volume(1_000_000), WAD, "V far above N_ref is capped");
    }

    function test_volume_zeroPredictionsIsZero() public pure {
        assertEq(_volume(0), 0, "V(0)");
    }

    function testFuzz_volumeAlwaysBounded(uint32 n) public pure {
        assertLe(_volume(n), WAD, "volume must never exceed 1");
    }
}
