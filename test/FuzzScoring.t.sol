// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {FixedPointMath} from "../src/libraries/FixedPointMath.sol";
import {NotchScore} from "../src/core/NotchScore.sol";
import {PredictionEngine} from "../src/core/PredictionEngine.sol";
import {MockOracle} from "./MockOracle.sol";

contract FuzzScoringTest is Test {
    using FixedPointMath for uint256;

    NotchScore public score;
    PredictionEngine public engine;
    MockOracle public oracle;

    uint256 constant WAD = 1e18;

    function setUp() public {
        oracle = new MockOracle();
        engine = new PredictionEngine(address(oracle));
        score = new NotchScore(address(engine));
        engine.setScoreRegistry(address(score));
    }

    // Fuzz: EMA should always be between 0 and WAD
    function testFuzz_emaAlwaysBounded(uint256 previous, uint256 current, uint256 decay) public pure {
        previous = bound(previous, 0, WAD);
        current = bound(current, 0, WAD);
        decay = bound(decay, 0, WAD);

        uint256 result = FixedPointMath.ema(previous, current, decay);
        assertLe(result, WAD);
    }

    // Fuzz: squaredDiff should never overflow for WAD-range inputs
    function testFuzz_squaredDiffNoOverflow(uint256 a, uint256 b) public pure {
        a = bound(a, 0, WAD);
        b = bound(b, 0, WAD);

        uint256 result = FixedPointMath.squaredDiffWad(a, b);
        assertLe(result, WAD); // (1-0)^2 = 1 is the max
    }

    // Fuzz: mulWad should not overflow for reasonable inputs
    function testFuzz_mulWadBounded(uint256 a, uint256 b) public pure {
        a = bound(a, 0, WAD);
        b = bound(b, 0, WAD);

        uint256 result = FixedPointMath.mulWad(a, b);
        assertLe(result, WAD);
    }

    // Fuzz: confidence must be 1-99
    function testFuzz_confidenceBounds(uint8 conf) public pure {
        conf = uint8(bound(conf, 1, 99));
        uint256 confWad = uint256(conf) * WAD / 100;
        assertLe(confWad, WAD);
        assertGt(confWad, 0);
    }

    // Fuzz: score should always be between 0 and WAD
    function testFuzz_compositeScoreBounded(uint8 numCorrect, uint8 numWrong) public {
        numCorrect = uint8(bound(numCorrect, 0, 20));
        numWrong = uint8(bound(numWrong, 0, 20));
        if (numCorrect + numWrong == 0) return;

        address predictor = makeAddr("fuzzPredictor");

        for (uint8 i = 0; i < numCorrect; i++) {
            vm.prank(address(engine));
            score.onPredictionResolved(predictor, 0, true, 70);
        }
        for (uint8 i = 0; i < numWrong; i++) {
            vm.prank(address(engine));
            score.onPredictionResolved(predictor, 0, false, 70);
        }

        uint256 composite = score.getScore(predictor);
        assertLe(composite, WAD);
    }
}
