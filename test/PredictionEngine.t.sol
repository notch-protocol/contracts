// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {PredictionEngine} from "../src/core/PredictionEngine.sol";
import {NotchScore} from "../src/core/NotchScore.sol";
import {INotchScore} from "../src/interfaces/INotchScore.sol";
import {MockOracle} from "./MockOracle.sol";

contract PredictionEngineTest is Test {
    PredictionEngine public engine;
    NotchScore public score;
    MockOracle public oracle;

    address public predictor = makeAddr("predictor");
    address public resolver = makeAddr("resolver");
    bytes32 public constant ETH_USD = keccak256("ETH/USD");
    bytes32 public constant SALT = keccak256("mysecret");

    function setUp() public {
        oracle = new MockOracle();
        engine = new PredictionEngine(address(oracle));
        score = new NotchScore(address(engine));
        engine.setScoreRegistry(address(score));

        // Fund engine for resolve bounties
        vm.deal(address(engine), 1 ether);
    }

    // ─── Helpers ─────────────────────────────────────────────────────

    function _makePrediction(
        address _predictor,
        Direction _direction,
        uint256 _targetPrice,
        uint256 _resolveTime,
        uint8 _confidence
    ) internal pure returns (PredictionEngine.Prediction memory) {
        return PredictionEngine.Prediction({
            predictor: _predictor,
            asset: ETH_USD,
            direction: _direction == Direction.ABOVE
                ? PredictionEngine.Direction.ABOVE
                : PredictionEngine.Direction.BELOW,
            targetPrice: _targetPrice,
            resolveTime: _resolveTime,
            confidence: _confidence
        });
    }

    enum Direction {
        BELOW,
        ABOVE
    }

    function _commitHash(PredictionEngine.Prediction memory pred, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(abi.encode(pred, salt));
    }

    function _fullCycle(
        Direction dir,
        uint256 targetPrice,
        uint256 actualPrice,
        uint8 confidence
    ) internal returns (uint256 predId) {
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, dir, targetPrice, resolveTime, confidence);
        bytes32 hash = _commitHash(pred, SALT);

        // Commit
        vm.prank(predictor);
        predId = engine.commit(hash);

        // Advance past reveal delay
        vm.warp(block.timestamp + 6 minutes);

        // Reveal
        vm.prank(predictor);
        engine.reveal(predId, pred, SALT);

        // Set oracle price at resolve time
        oracle.setPrice(ETH_USD, actualPrice, resolveTime);

        // Advance to resolve time
        vm.warp(resolveTime + 1);

        // Resolve
        vm.prank(resolver);
        engine.resolve(predId);
    }

    // ─── Commit Tests ────────────────────────────────────────────────

    function test_commit_basic() public {
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, block.timestamp + 1 days, 78);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);

        assertEq(id, 1);
        assertEq(engine.commitHashToId(hash), 1);
        (bytes32 storedHash, address storedPredictor,,,,,,,,,,) = engine.predictions(id);
        assertEq(storedHash, hash);
        assertEq(storedPredictor, predictor);
    }

    function test_commit_duplicate_hash_reverts() public {
        bytes32 hash = keccak256("duplicate");

        vm.prank(predictor);
        engine.commit(hash);

        vm.expectRevert(PredictionEngine.CommitHashAlreadyUsed.selector);
        vm.prank(predictor);
        engine.commit(hash);
    }

    function test_commit_increments_id() public {
        vm.startPrank(predictor);
        uint256 id1 = engine.commit(keccak256("a"));
        uint256 id2 = engine.commit(keccak256("b"));
        uint256 id3 = engine.commit(keccak256("c"));
        vm.stopPrank();

        assertEq(id1, 1);
        assertEq(id2, 2);
        assertEq(id3, 3);
    }

    // ─── Reveal Tests ────────────────────────────────────────────────

    function test_reveal_basic() public {
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 78);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);

        // Advance past delay
        vm.warp(block.timestamp + 6 minutes);

        vm.prank(predictor);
        engine.reveal(id, pred, SALT);

        (,,,, uint48 storedResolveTime, PredictionEngine.Status status, bytes32 asset,,,,, ) = engine.predictions(id);
        assertEq(uint8(status), uint8(PredictionEngine.Status.REVEALED));
        assertEq(asset, ETH_USD);
        assertEq(storedResolveTime, uint48(resolveTime));
    }

    function test_reveal_too_early_reverts() public {
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 78);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);

        // Don't advance time — should fail
        vm.expectRevert();
        vm.prank(predictor);
        engine.reveal(id, pred, SALT);
    }

    function test_reveal_wrong_salt_reverts() public {
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 78);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);
        vm.warp(block.timestamp + 6 minutes);

        vm.expectRevert(PredictionEngine.HashMismatch.selector);
        vm.prank(predictor);
        engine.reveal(id, pred, keccak256("wrongsalt"));
    }

    function test_reveal_invalid_confidence_reverts() public {
        // Confidence = 0
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 0);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);
        vm.warp(block.timestamp + 6 minutes);

        vm.expectRevert(PredictionEngine.InvalidConfidence.selector);
        vm.prank(predictor);
        engine.reveal(id, pred, SALT);
    }

    // ─── Resolve Tests ───────────────────────────────────────────────

    function test_resolve_correct_above() public {
        // Predict ETH above 4200, actual is 4500 → correct
        uint256 id = _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 78);

        (,,,,, PredictionEngine.Status status,,,,,, bool correct) = engine.predictions(id);
        assertEq(uint8(status), uint8(PredictionEngine.Status.RESOLVED_CORRECT));
        assertTrue(correct);
        assertEq(engine.predictorCorrectCount(predictor), 1);
        assertEq(engine.predictorResolvedCount(predictor), 1);
    }

    function test_resolve_wrong_above() public {
        // Predict ETH above 4200, actual is 3800 → wrong
        uint256 id = _fullCycle(Direction.ABOVE, 4200e18, 3800e18, 78);

        (,,,,, PredictionEngine.Status status,,,,,, bool correct) = engine.predictions(id);
        assertEq(uint8(status), uint8(PredictionEngine.Status.RESOLVED_WRONG));
        assertFalse(correct);
    }

    function test_resolve_correct_below() public {
        // Predict ETH below 4200, actual is 3800 → correct
        uint256 id = _fullCycle(Direction.BELOW, 4200e18, 3800e18, 60);

        (,,,,, PredictionEngine.Status status,,,,,, bool correct) = engine.predictions(id);
        assertEq(uint8(status), uint8(PredictionEngine.Status.RESOLVED_CORRECT));
        assertTrue(correct);
    }

    function test_resolve_too_early_reverts() public {
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 78);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);
        vm.warp(block.timestamp + 6 minutes);
        vm.prank(predictor);
        engine.reveal(id, pred, SALT);

        // Don't advance to resolveTime
        vm.expectRevert();
        engine.resolve(id);
    }

    function test_resolve_expired() public {
        uint256 resolveTime = block.timestamp + 1 days;
        PredictionEngine.Prediction memory pred =
            _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 78);
        bytes32 hash = _commitHash(pred, SALT);

        vm.prank(predictor);
        uint256 id = engine.commit(hash);
        vm.warp(block.timestamp + 6 minutes);
        vm.prank(predictor);
        engine.reveal(id, pred, SALT);

        // Warp past resolution window
        vm.warp(resolveTime + 8 days);
        engine.resolve(id);

        (,,,,, PredictionEngine.Status status,,,,,,) = engine.predictions(id);
        assertEq(uint8(status), uint8(PredictionEngine.Status.EXPIRED));
    }

    function test_resolve_bounty_paid() public {
        uint256 resolverBalanceBefore = resolver.balance;
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 78);
        uint256 resolverBalanceAfter = resolver.balance;

        assertEq(resolverBalanceAfter - resolverBalanceBefore, engine.resolveBounty());
    }

    // ─── Score Integration Tests ─────────────────────────────────────

    function test_score_updates_on_resolve() public {
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 78);

        assertEq(score.getPredictionCount(predictor), 1);
        uint256 notchScore = score.getScore(predictor);
        assertGt(notchScore, 0);
    }

    function test_score_accuracy_ema() public {
        // 3 correct predictions, then 1 wrong
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 80);
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 80);
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 80);
        _fullCycle(Direction.ABOVE, 4200e18, 3800e18, 80); // wrong

        uint256 rawAccuracy = score.getRawAccuracy(predictor);
        // Raw: 3/4 = 0.75
        assertApproxEqAbs(rawAccuracy, 0.75e18, 0.01e18);

        // EMA should be lower than 1.0 but higher than raw due to recency weighting
        INotchScore.Score memory breakdown = score.getScoreBreakdown(predictor);
        assertGt(breakdown.accuracy, 0);
    }

    function test_score_brier_perfect_calibration() public {
        // Predictor says 50% confident, and is right ~50% of the time
        // This should give good calibration
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 50); // correct
        _fullCycle(Direction.ABOVE, 4200e18, 3800e18, 50); // wrong

        uint256 brier = score.getBrierScore(predictor);
        // Perfect calibration at 50%: Brier = (0.5 - 1)^2 + (0.5 - 0)^2 / 2 = 0.25
        assertApproxEqAbs(brier, 0.25e18, 0.01e18);
    }

    function test_score_brier_overconfident() public {
        // Says 95% confident, but wrong half the time → bad Brier
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 95); // correct
        _fullCycle(Direction.ABOVE, 4200e18, 3800e18, 95); // wrong

        uint256 brier = score.getBrierScore(predictor);
        // (0.95-1)^2 + (0.95-0)^2 / 2 = (0.0025 + 0.9025)/2 = 0.4525
        assertApproxEqAbs(brier, 0.4525e18, 0.01e18);
    }

    function test_score_volume_increases() public {
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 70);
        INotchScore.Score memory s1 = score.getScoreBreakdown(predictor);

        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 70);
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 70);
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 70);
        INotchScore.Score memory s2 = score.getScoreBreakdown(predictor);

        assertGt(s2.volume, s1.volume);
    }

    // ─── Batch Resolve ───────────────────────────────────────────────

    function test_batch_resolve() public {
        // Create 3 predictions
        uint256[] memory ids = new uint256[](3);
        for (uint256 i = 0; i < 3; i++) {
            uint256 resolveTime = block.timestamp + 1 days;
            PredictionEngine.Prediction memory pred =
                _makePrediction(predictor, Direction.ABOVE, 4200e18, resolveTime, 70);
            bytes32 salt = keccak256(abi.encode("salt", i));
            bytes32 hash = keccak256(abi.encode(pred, salt));

            vm.prank(predictor);
            ids[i] = engine.commit(hash);

            vm.warp(block.timestamp + 6 minutes);
            vm.prank(predictor);
            engine.reveal(ids[i], pred, salt);

            oracle.setPrice(ETH_USD, 4500e18, resolveTime);
            vm.warp(resolveTime + 1);
        }

        engine.batchResolve(ids);

        assertEq(engine.predictorResolvedCount(predictor), 3);
        assertEq(engine.predictorCorrectCount(predictor), 3);
    }

    // ─── History / View Tests ────────────────────────────────────────

    function test_predictor_history() public {
        _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 70);
        _fullCycle(Direction.BELOW, 4200e18, 3800e18, 60);

        uint256[] memory history = engine.getPredictorHistory(predictor);
        assertEq(history.length, 2);
        assertEq(engine.getPredictorHistoryLength(predictor), 2);
    }

    function test_history_slice() public {
        for (uint256 i = 0; i < 5; i++) {
            _fullCycle(Direction.ABOVE, 4200e18, 4500e18, 70);
        }

        uint256[] memory slice = engine.getPredictorHistorySlice(predictor, 1, 3);
        assertEq(slice.length, 3);
        assertEq(slice[0], 2); // ids start at 1, offset=1 means 2nd element
    }

    // ─── Admin Tests ─────────────────────────────────────────────────

    function test_only_owner_can_set_oracle() public {
        vm.prank(predictor);
        vm.expectRevert(PredictionEngine.NotOwner.selector);
        engine.setOracle(address(0x1234));
    }

    function test_owner_can_set_oracle() public {
        engine.setOracle(address(0x1234));
        assertEq(address(engine.oracle()), address(0x1234));
    }
}
