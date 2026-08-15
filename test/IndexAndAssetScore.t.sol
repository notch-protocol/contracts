// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {NotchIndex} from "../src/modules/NotchIndex.sol";
import {AssetScoreTracker} from "../src/modules/AssetScoreTracker.sol";
import {NotchScore} from "../src/core/NotchScore.sol";
import {INotchScore} from "../src/interfaces/INotchScore.sol";
import {PredictionEngine} from "../src/core/PredictionEngine.sol";
import {MockOracle} from "./MockOracle.sol";

// ─── Mock NotchScore for Index tests ────────────────────────────────
/// @dev Lets us set arbitrary scores for predictors without running full prediction cycles
contract MockNotchScore is INotchScore {
    mapping(address => uint256) public scores;
    mapping(address => Score) public breakdowns;
    mapping(address => uint256) public counts;

    function setScore(address predictor, uint256 _score) external {
        scores[predictor] = _score;
        counts[predictor] = 1; // non-zero so it's considered active
    }

    function getScore(address predictor) external view override returns (uint256) {
        return scores[predictor];
    }

    function getScoreBreakdown(address predictor) external view override returns (Score memory) {
        return breakdowns[predictor];
    }

    function getPredictionCount(address predictor) external view override returns (uint256) {
        return counts[predictor];
    }

    function getCalibration(address) external pure override returns (uint256) {
        return 0;
    }

    function isActive(address predictor) external view override returns (bool) {
        return counts[predictor] > 0;
    }
}

// ─── NotchIndex Tests ───────────────────────────────────────────────

contract NotchIndexTest is Test {
    NotchIndex public index;
    MockNotchScore public mockScore;

    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public carol = makeAddr("carol");
    address public subscriber = makeAddr("subscriber");

    address public predictorA = makeAddr("predictorA");
    address public predictorB = makeAddr("predictorB");
    address public predictorC = makeAddr("predictorC");

    function setUp() public {
        mockScore = new MockNotchScore();
        index = new NotchIndex(address(mockScore));

        // Set mock scores
        mockScore.setScore(predictorA, 0.80e18);
        mockScore.setScore(predictorB, 0.60e18);
        mockScore.setScore(predictorC, 0.40e18);

        vm.deal(subscriber, 10 ether);
    }

    // ─── Creation ────────────────────────────────────────────────────

    function test_createIndex_basic() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 0.60e18;
        weights[1] = 0.40e18;

        vm.prank(alice);
        uint256 indexId = index.createIndex("Top 2 Index", predictors, weights);

        assertEq(indexId, 1);

        (address[] memory retPredictors, uint256[] memory retWeights) = index.getIndexComposition(indexId);
        assertEq(retPredictors.length, 2);
        assertEq(retPredictors[0], predictorA);
        assertEq(retPredictors[1], predictorB);
        assertEq(retWeights[0], 0.60e18);
        assertEq(retWeights[1], 0.40e18);
    }

    function test_createIndex_emitsEvent() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 0.50e18;
        weights[1] = 0.50e18;

        vm.expectEmit(true, false, false, true);
        emit NotchIndex.IndexCreated(1, "Equal Weight", alice, predictors, weights);

        vm.prank(alice);
        index.createIndex("Equal Weight", predictors, weights);
    }

    function test_createIndex_reverts_emptyPredictors() public {
        address[] memory predictors = new address[](0);
        uint256[] memory weights = new uint256[](0);

        vm.expectRevert(NotchIndex.EmptyIndex.selector);
        index.createIndex("Empty", predictors, weights);
    }

    function test_createIndex_reverts_mismatchedLengths() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        vm.expectRevert(NotchIndex.ArrayLengthMismatch.selector);
        index.createIndex("Bad", predictors, weights);
    }

    function test_createIndex_reverts_weightsNotSumToWad() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 0.60e18;
        weights[1] = 0.60e18; // sum = 1.2e18

        vm.expectRevert(NotchIndex.WeightsSumInvalid.selector);
        index.createIndex("Bad", predictors, weights);
    }

    function test_createIndex_reverts_zeroWeight() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 1e18;
        weights[1] = 0;

        vm.expectRevert(NotchIndex.ZeroWeight.selector);
        index.createIndex("Bad", predictors, weights);
    }

    function test_createIndex_incrementsId() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        uint256 id1 = index.createIndex("One", predictors, weights);
        uint256 id2 = index.createIndex("Two", predictors, weights);

        assertEq(id1, 1);
        assertEq(id2, 2);
    }

    // ─── Subscription ────────────────────────────────────────────────

    function test_subscribeIndex_free() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        uint256 indexId = index.createIndex("Free", predictors, weights);
        // fee defaults to 0

        vm.prank(subscriber);
        index.subscribeIndex(indexId);

        assertTrue(index.subscriptions(indexId, subscriber));
    }

    function test_subscribeIndex_paid() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        vm.prank(alice);
        uint256 indexId = index.createIndex("Premium", predictors, weights);

        vm.prank(alice);
        index.setSubscriptionFee(indexId, 0.1 ether);

        vm.prank(subscriber);
        index.subscribeIndex{value: 0.1 ether}(indexId);

        assertTrue(index.subscriptions(indexId, subscriber));
        assertEq(index.indexRevenue(indexId), 0.1 ether);
    }

    function test_subscribeIndex_reverts_insufficientPayment() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        vm.prank(alice);
        uint256 indexId = index.createIndex("Premium", predictors, weights);

        vm.prank(alice);
        index.setSubscriptionFee(indexId, 0.1 ether);

        vm.expectRevert(NotchIndex.InsufficientPayment.selector);
        vm.prank(subscriber);
        index.subscribeIndex{value: 0.05 ether}(indexId);
    }

    function test_subscribeIndex_reverts_alreadySubscribed() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        uint256 indexId = index.createIndex("Free", predictors, weights);

        vm.prank(subscriber);
        index.subscribeIndex(indexId);

        vm.expectRevert(NotchIndex.AlreadySubscribed.selector);
        vm.prank(subscriber);
        index.subscribeIndex(indexId);
    }

    function test_subscribeIndex_emitsEvent() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        uint256 indexId = index.createIndex("Free", predictors, weights);

        vm.expectEmit(true, true, false, true);
        emit NotchIndex.IndexSubscribed(indexId, subscriber, 0);

        vm.prank(subscriber);
        index.subscribeIndex(indexId);
    }

    function test_subscribeIndex_reverts_notFound() public {
        vm.expectRevert(NotchIndex.IndexNotFound.selector);
        index.subscribeIndex(999);
    }

    // ─── Rebalance ───────────────────────────────────────────────────

    function test_rebalance_proportionalToScores() public {
        address[] memory predictors = new address[](3);
        predictors[0] = predictorA;
        predictors[1] = predictorB;
        predictors[2] = predictorC;

        uint256[] memory weights = new uint256[](3);
        weights[0] = 0.34e18;
        weights[1] = 0.33e18;
        weights[2] = 0.33e18;

        uint256 indexId = index.createIndex("Top 3", predictors, weights);

        // Scores: A=0.80, B=0.60, C=0.40  total=1.80
        // Expected: A=0.80/1.80, B=0.60/1.80, C=remainder
        index.rebalance(indexId);

        (, uint256[] memory newWeights) = index.getIndexComposition(indexId);

        // A: 0.80/1.80 ~= 0.4444e18
        assertApproxEqAbs(newWeights[0], 0.4444e18, 0.001e18);
        // B: 0.60/1.80 ~= 0.3333e18
        assertApproxEqAbs(newWeights[1], 0.3333e18, 0.001e18);
        // C: remainder ~= 0.2222e18
        assertApproxEqAbs(newWeights[2], 0.2222e18, 0.001e18);

        // Verify weights still sum to WAD exactly
        uint256 total = newWeights[0] + newWeights[1] + newWeights[2];
        assertEq(total, 1e18);
    }

    function test_rebalance_emitsEvent() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 0.50e18;
        weights[1] = 0.50e18;

        uint256 indexId = index.createIndex("Balanced", predictors, weights);

        // Just check that the event is emitted (don't check data in detail)
        vm.expectEmit(true, false, false, false);
        emit NotchIndex.IndexRebalanced(indexId, weights, weights);

        index.rebalance(indexId);
    }

    function test_rebalance_reverts_allZeroScores() public {
        address predictorX = makeAddr("predictorX");

        address[] memory predictors = new address[](1);
        predictors[0] = predictorX;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        uint256 indexId = index.createIndex("Zero", predictors, weights);

        // predictorX has score = 0 (no mock score set)
        vm.expectRevert(NotchIndex.NoScoresToRebalance.selector);
        index.rebalance(indexId);
    }

    // ─── Index Score ─────────────────────────────────────────────────

    function test_getIndexScore_weightedAverage() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 0.70e18;
        weights[1] = 0.30e18;

        uint256 indexId = index.createIndex("Weighted", predictors, weights);

        // Expected: 0.70 * 0.80 + 0.30 * 0.60 = 0.56 + 0.18 = 0.74
        uint256 score = index.getIndexScore(indexId);
        assertApproxEqAbs(score, 0.74e18, 0.001e18);
    }

    function test_getIndexScore_afterRebalance() public {
        address[] memory predictors = new address[](2);
        predictors[0] = predictorA;
        predictors[1] = predictorB;

        uint256[] memory weights = new uint256[](2);
        weights[0] = 0.50e18;
        weights[1] = 0.50e18;

        uint256 indexId = index.createIndex("Balanced", predictors, weights);

        uint256 scoreBefore = index.getIndexScore(indexId);

        index.rebalance(indexId);

        uint256 scoreAfter = index.getIndexScore(indexId);

        // After rebalance, the higher-scoring predictor gets more weight,
        // so the weighted average should increase or stay the same
        assertGe(scoreAfter, scoreBefore);
    }

    // ─── Deactivation ────────────────────────────────────────────────

    function test_deactivateIndex_preventsSubscription() public {
        address[] memory predictors = new address[](1);
        predictors[0] = predictorA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 1e18;

        vm.prank(alice);
        uint256 indexId = index.createIndex("Temp", predictors, weights);

        vm.prank(alice);
        index.deactivateIndex(indexId);

        vm.expectRevert(NotchIndex.IndexNotActive.selector);
        vm.prank(subscriber);
        index.subscribeIndex(indexId);
    }
}

// ─── AssetScoreTracker Tests ────────────────────────────────────────

contract AssetScoreTrackerTest is Test {
    AssetScoreTracker public tracker;

    address public engine = makeAddr("engine");
    address public predictor = makeAddr("predictor");

    bytes32 public constant ETH_USD = keccak256("ETH/USD");
    bytes32 public constant BTC_USD = keccak256("BTC/USD");
    bytes32 public constant SOL_USD = keccak256("SOL/USD");

    function setUp() public {
        tracker = new AssetScoreTracker(engine);
    }

    // ─── Helpers ─────────────────────────────────────────────────────

    function _resolve(bytes32 asset, bool correct, uint8 confidence) internal {
        vm.prank(engine);
        tracker.onPredictionResolved(predictor, asset, correct, confidence);
    }

    // ─── Basic Tracking ──────────────────────────────────────────────

    function test_singlePrediction_correct() public {
        _resolve(ETH_USD, true, 80);

        (uint64 totalResolved, uint64 totalCorrect,,) = tracker.assetStats(predictor, ETH_USD);
        assertEq(totalResolved, 1);
        assertEq(totalCorrect, 1);

        uint256 score = tracker.getAssetScore(predictor, ETH_USD);
        assertGt(score, 0);
    }

    function test_singlePrediction_wrong() public {
        _resolve(ETH_USD, false, 80);

        (uint64 totalResolved, uint64 totalCorrect,,) = tracker.assetStats(predictor, ETH_USD);
        assertEq(totalResolved, 1);
        assertEq(totalCorrect, 0);

        uint256 score = tracker.getAssetScore(predictor, ETH_USD);
        // Wrong prediction with high confidence => low calibration, zero accuracy
        // Accuracy = 0, Calibration = 1 - (0.80 - 0)^2 = 1 - 0.64 = 0.36
        // Score = 0.60 * 0 + 0.40 * 0.36 = 0.144
        assertApproxEqAbs(score, 0.144e18, 0.001e18);
    }

    function test_multipleAssets_tracked() public {
        _resolve(ETH_USD, true, 70);
        _resolve(BTC_USD, false, 60);
        _resolve(SOL_USD, true, 90);

        assertEq(tracker.getPredictorAssetCount(predictor), 3);

        bytes32[] memory assets = tracker.getPredictorAssets(predictor);
        assertEq(assets.length, 3);
        assertEq(assets[0], ETH_USD);
        assertEq(assets[1], BTC_USD);
        assertEq(assets[2], SOL_USD);
    }

    function test_sameAsset_multipleResolutions() public {
        // 3 correct, 1 wrong for ETH/USD
        _resolve(ETH_USD, true, 75);
        _resolve(ETH_USD, true, 75);
        _resolve(ETH_USD, true, 75);
        _resolve(ETH_USD, false, 75);

        (uint64 totalResolved, uint64 totalCorrect,,) = tracker.assetStats(predictor, ETH_USD);
        assertEq(totalResolved, 4);
        assertEq(totalCorrect, 3);

        // EMA accuracy should reflect recent wrong prediction
        AssetScoreTracker.AssetScoreView memory v = tracker.getAssetBreakdown(predictor, ETH_USD);
        assertGt(v.accuracy, 0);
        assertLt(v.accuracy, 1e18); // not perfect
    }

    // ─── Asset Breakdown ─────────────────────────────────────────────

    function test_assetBreakdown_perfectCalibration() public {
        // 50% confidence, right half the time
        _resolve(ETH_USD, true, 50);
        _resolve(ETH_USD, false, 50);

        AssetScoreTracker.AssetScoreView memory v = tracker.getAssetBreakdown(predictor, ETH_USD);

        // Brier = avg((0.5-1)^2, (0.5-0)^2) = avg(0.25, 0.25) = 0.25
        // Calibration = 1 - 0.25 = 0.75
        assertApproxEqAbs(v.calibration, 0.75e18, 0.01e18);
    }

    function test_assetBreakdown_overconfident() public {
        // 95% confidence but wrong
        _resolve(ETH_USD, false, 95);

        AssetScoreTracker.AssetScoreView memory v = tracker.getAssetBreakdown(predictor, ETH_USD);

        // Brier = (0.95 - 0)^2 = 0.9025
        // Calibration = 1 - 0.9025 = 0.0975
        assertApproxEqAbs(v.calibration, 0.0975e18, 0.01e18);
    }

    function test_assetBreakdown_emptyReturnsZeros() public {
        AssetScoreTracker.AssetScoreView memory v = tracker.getAssetBreakdown(predictor, ETH_USD);
        assertEq(v.accuracy, 0);
        assertEq(v.calibration, 0);
    }

    // ─── Best Asset ──────────────────────────────────────────────────

    function test_getBestAsset_singleAsset() public {
        _resolve(ETH_USD, true, 80);

        bytes32 best = tracker.getBestAsset(predictor);
        assertEq(best, ETH_USD);
    }

    function test_getBestAsset_multipleAssets() public {
        // ETH: all correct with high confidence
        _resolve(ETH_USD, true, 90);
        _resolve(ETH_USD, true, 90);
        _resolve(ETH_USD, true, 90);

        // BTC: mixed results
        _resolve(BTC_USD, true, 60);
        _resolve(BTC_USD, false, 60);

        // SOL: all wrong
        _resolve(SOL_USD, false, 70);
        _resolve(SOL_USD, false, 70);

        bytes32 best = tracker.getBestAsset(predictor);
        assertEq(best, ETH_USD);
    }

    function test_getBestAsset_reverts_noPredictions() public {
        vm.expectRevert(AssetScoreTracker.NoPredictions.selector);
        tracker.getBestAsset(predictor);
    }

    function test_getBestAsset_changesOverTime() public {
        // Initially BTC is best
        _resolve(BTC_USD, true, 90);
        _resolve(ETH_USD, false, 50);

        bytes32 best1 = tracker.getBestAsset(predictor);
        assertEq(best1, BTC_USD);

        // Now ETH catches up with many correct predictions and BTC degrades heavily
        for (uint256 i = 0; i < 15; i++) {
            _resolve(ETH_USD, true, 80);
        }
        for (uint256 i = 0; i < 10; i++) {
            _resolve(BTC_USD, false, 50);
        }

        bytes32 best2 = tracker.getBestAsset(predictor);
        assertEq(best2, ETH_USD);
    }

    // ─── Access Control ──────────────────────────────────────────────

    function test_onlyEngine_canResolve() public {
        vm.prank(predictor);
        vm.expectRevert(AssetScoreTracker.OnlyPredictionEngine.selector);
        tracker.onPredictionResolved(predictor, ETH_USD, true, 80);
    }

    // ─── EMA Tracking ────────────────────────────────────────────────

    function test_ema_accuracy_decays() public {
        // 5 correct in a row then 3 wrong — EMA should drop
        for (uint256 i = 0; i < 5; i++) {
            _resolve(ETH_USD, true, 70);
        }

        AssetScoreTracker.AssetScoreView memory v1 = tracker.getAssetBreakdown(predictor, ETH_USD);

        for (uint256 i = 0; i < 3; i++) {
            _resolve(ETH_USD, false, 70);
        }

        AssetScoreTracker.AssetScoreView memory v2 = tracker.getAssetBreakdown(predictor, ETH_USD);

        assertGt(v1.accuracy, v2.accuracy);
    }

    // ─── Event Emission ──────────────────────────────────────────────

    function test_emitsAssetScoreUpdated() public {
        vm.expectEmit(true, true, false, true);
        emit AssetScoreTracker.AssetScoreUpdated(predictor, ETH_USD, 1, 1);

        vm.prank(engine);
        tracker.onPredictionResolved(predictor, ETH_USD, true, 80);
    }
}
