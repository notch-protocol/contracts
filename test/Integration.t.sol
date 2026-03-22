// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PredictionEngine} from "../src/core/PredictionEngine.sol";
import {NotchScore} from "../src/core/NotchScore.sol";
import {NotchPassMarket} from "../src/core/NotchPassMarket.sol";
import {INotchScore} from "../src/interfaces/INotchScore.sol";
import {MockOracle} from "./MockOracle.sol";

/// @title Integration Test — Full lifecycle: commit → reveal → resolve → score → pass → redeem
contract IntegrationTest is Test {
    PredictionEngine public engine;
    NotchScore public score;
    NotchPassMarket public market;
    MockOracle public oracle;

    address public deployer;
    address public treasury = makeAddr("treasury");
    address public alice = makeAddr("alice"); // predictor
    address public bob = makeAddr("bob"); // consumer
    address public carol = makeAddr("carol"); // secondary buyer
    address public keeper = makeAddr("keeper"); // resolver

    bytes32 public constant ETH_USD = keccak256("ETH/USD");
    bytes32 public constant BTC_USD = keccak256("BTC/USD");

    function setUp() public {
        deployer = address(this);

        // Deploy core stack
        oracle = new MockOracle();
        engine = new PredictionEngine(address(oracle));
        score = new NotchScore(address(engine));
        market = new NotchPassMarket(treasury, address(score));

        // Wire up
        engine.setScoreRegistry(address(score));

        // Fund
        vm.deal(address(engine), 1 ether);
        vm.deal(bob, 10 ether);
        vm.deal(carol, 10 ether);
        vm.deal(alice, 1 ether);
    }

    // ─── Helpers ─────────────────────────────────────────────────────

    function _commitRevealResolve(
        address predictor,
        bytes32 asset,
        PredictionEngine.Direction direction,
        uint256 targetPrice,
        uint256 actualPrice,
        uint8 confidence,
        bytes32 salt
    ) internal returns (uint256 predId) {
        uint256 resolveTime = block.timestamp + 1 days;

        PredictionEngine.Prediction memory pred = PredictionEngine.Prediction({
            predictor: predictor,
            asset: asset,
            direction: direction,
            targetPrice: targetPrice,
            resolveTime: resolveTime,
            confidence: confidence
        });

        bytes32 hash = keccak256(abi.encode(pred, salt));

        // Commit
        vm.prank(predictor);
        predId = engine.commit(hash);

        // Wait for reveal delay
        vm.warp(block.timestamp + 6 minutes);

        // Reveal
        vm.prank(predictor);
        engine.reveal(predId, pred, salt);

        // Set price and advance to resolve time
        oracle.setPrice(asset, actualPrice, resolveTime);
        vm.warp(resolveTime + 1);

        // Keeper resolves
        vm.prank(keeper);
        engine.resolve(predId);
    }

    // ─── Full Lifecycle Test ─────────────────────────────────────────

    function test_fullLifecycle() public {
        // ============================================================
        // PHASE 1: Alice builds her track record
        // ============================================================

        // Prediction 1: ETH above $4,200 — actual $4,500 → CORRECT
        _commitRevealResolve(
            alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 78, keccak256("salt1")
        );

        // Prediction 2: BTC above $100,000 — actual $105,000 → CORRECT
        _commitRevealResolve(
            alice, BTC_USD, PredictionEngine.Direction.ABOVE, 100_000e18, 105_000e18, 85, keccak256("salt2")
        );

        // Prediction 3: ETH below $5,000 — actual $5,200 → WRONG
        _commitRevealResolve(
            alice, ETH_USD, PredictionEngine.Direction.BELOW, 5000e18, 5200e18, 60, keccak256("salt3")
        );

        // Prediction 4: ETH above $4,800 — actual $4,900 → CORRECT
        _commitRevealResolve(
            alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4800e18, 4900e18, 70, keccak256("salt4")
        );

        // Verify score state
        assertEq(score.getPredictionCount(alice), 4);
        assertEq(engine.predictorCorrectCount(alice), 3);
        assertEq(engine.predictorResolvedCount(alice), 4);

        uint256 aliceScore = score.getScore(alice);
        assertGt(aliceScore, 0, "Alice should have a positive score");

        INotchScore.Score memory breakdown = score.getScoreBreakdown(alice);
        assertGt(breakdown.accuracy, 0, "Accuracy should be > 0");
        assertGt(breakdown.calibration, 0, "Calibration should be > 0");
        assertGt(breakdown.volume, 0, "Volume should be > 0");

        emit log_named_uint("Alice Notch Score", aliceScore);
        emit log_named_uint("  Accuracy (EMA)", breakdown.accuracy);
        emit log_named_uint("  Calibration", breakdown.calibration);
        emit log_named_uint("  Consistency", breakdown.consistency);
        emit log_named_uint("  Volume", breakdown.volume);

        // ============================================================
        // PHASE 2: Alice creates a Notch Pass for sale
        // ============================================================

        uint256 passPrice = 0.5 ether;
        uint256 numPredictions = 5;

        vm.prank(alice);
        uint256 passId = market.createPass(numPredictions, passPrice);

        assertEq(market.balanceOf(alice, passId), 1);

        // ============================================================
        // PHASE 3: Bob buys Alice's pass
        // ============================================================

        uint256 aliceBalBefore = alice.balance;

        vm.prank(bob);
        market.buyPass{value: passPrice}(passId);

        // Bob holds the pass
        assertEq(market.balanceOf(bob, passId), 1);
        assertEq(market.balanceOf(alice, passId), 0);

        // Alice got paid (minus 2.5% fee)
        uint256 fee = (passPrice * 250) / 10_000;
        assertEq(alice.balance - aliceBalBefore, passPrice - fee);
        assertEq(market.accumulatedFees(), fee);

        // ============================================================
        // PHASE 4: Alice makes new predictions, Bob redeems against pass
        // ============================================================

        uint256 pred5 = _commitRevealResolve(
            alice, ETH_USD, PredictionEngine.Direction.ABOVE, 5000e18, 5100e18, 72, keccak256("salt5")
        );

        // Bob redeems prediction 5 against his pass
        vm.prank(bob);
        market.redeemPrediction(passId, pred5);

        assertEq(market.getRemainingRedemptions(passId), numPredictions - 1);
        assertTrue(market.isPredictionRedeemed(passId, pred5));

        // ============================================================
        // PHASE 5: Bob resells pass on secondary market
        // ============================================================

        uint256 resalePrice = 0.8 ether; // premium — Alice's score improved

        vm.prank(bob);
        uint256 listingId = market.listPass(passId, resalePrice);

        uint256 bobBalBefore = bob.balance;

        vm.prank(carol);
        market.fillOrder{value: resalePrice}(listingId);

        // Carol holds the pass
        assertEq(market.balanceOf(carol, passId), 1);
        assertEq(market.balanceOf(bob, passId), 0);

        // Bob got paid
        uint256 secondaryFee = (resalePrice * 250) / 10_000;
        assertEq(bob.balance - bobBalBefore, resalePrice - secondaryFee);

        // Total fees accumulated from both trades
        assertEq(market.accumulatedFees(), fee + secondaryFee);

        // ============================================================
        // PHASE 6: Carol continues redeeming
        // ============================================================

        uint256 pred6 = _commitRevealResolve(
            alice, BTC_USD, PredictionEngine.Direction.ABOVE, 110_000e18, 115_000e18, 80, keccak256("salt6")
        );

        vm.prank(carol);
        market.redeemPrediction(passId, pred6);

        assertEq(market.getRemainingRedemptions(passId), numPredictions - 2);

        // Carol can't re-redeem the same prediction Bob already redeemed
        vm.prank(carol);
        vm.expectRevert(NotchPassMarket.AlreadyRedeemed.selector);
        market.redeemPrediction(passId, pred5);

        // ============================================================
        // PHASE 7: Withdraw fees to treasury
        // ============================================================

        uint256 totalFees = market.accumulatedFees();
        uint256 treasuryBalBefore = treasury.balance;

        market.withdrawFees();

        assertEq(treasury.balance - treasuryBalBefore, totalFees);
        assertEq(market.accumulatedFees(), 0);

        // ============================================================
        // FINAL: Verify Alice's updated score after 6 predictions
        // ============================================================

        assertEq(score.getPredictionCount(alice), 6);
        uint256 finalScore = score.getScore(alice);
        assertGt(finalScore, 0);

        INotchScore.Score memory finalBreakdown = score.getScoreBreakdown(alice);
        emit log_named_uint("Final Notch Score", finalScore);
        emit log_named_uint("  Accuracy (EMA)", finalBreakdown.accuracy);
        emit log_named_uint("  Calibration", finalBreakdown.calibration);
        emit log_named_uint("  Consistency", finalBreakdown.consistency);
        emit log_named_uint("  Volume", finalBreakdown.volume);
        emit log_named_uint("  Raw Accuracy", score.getRawAccuracy(alice));
        emit log_named_uint("  Brier Score", score.getBrierScore(alice));
    }

    // ─── Multi-predictor competition test ────────────────────────────

    function test_multiplePredicators_scoreComparison() public {
        address dave = makeAddr("dave"); // bad predictor

        // Alice: 4/5 correct with good calibration
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 75, keccak256("a1"));
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 80, keccak256("a2"));
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 70, keccak256("a3"));
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 78, keccak256("a4"));
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 3800e18, 55, keccak256("a5"));

        // Dave: 1/5 correct with overconfident calibration
        _commitRevealResolve(dave, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 3800e18, 95, keccak256("d1"));
        _commitRevealResolve(dave, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 3800e18, 90, keccak256("d2"));
        _commitRevealResolve(dave, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 3800e18, 88, keccak256("d3"));
        _commitRevealResolve(dave, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 3800e18, 92, keccak256("d4"));
        _commitRevealResolve(dave, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 85, keccak256("d5"));

        uint256 aliceScore = score.getScore(alice);
        uint256 daveScore = score.getScore(dave);

        emit log_named_uint("Alice Score", aliceScore);
        emit log_named_uint("Dave Score", daveScore);

        assertGt(aliceScore, daveScore, "Alice (good predictor) should outscore Dave (bad predictor)");

        // Dave's Brier score should be much worse (higher = worse)
        uint256 aliceBrier = score.getBrierScore(alice);
        uint256 daveBrier = score.getBrierScore(dave);
        assertGt(daveBrier, aliceBrier, "Dave's Brier score should be worse (higher)");
    }

    // ─── Batch resolution + keeper economics ─────────────────────────

    function test_batchResolveWithKeeper() public {
        uint256[] memory ids = new uint256[](5);

        // Create 5 predictions
        for (uint256 i = 0; i < 5; i++) {
            uint256 resolveTime = block.timestamp + 1 days;
            PredictionEngine.Prediction memory pred = PredictionEngine.Prediction({
                predictor: alice,
                asset: ETH_USD,
                direction: PredictionEngine.Direction.ABOVE,
                targetPrice: 4200e18,
                resolveTime: resolveTime,
                confidence: 75
            });

            bytes32 salt = keccak256(abi.encode("batch", i));
            bytes32 hash = keccak256(abi.encode(pred, salt));

            vm.prank(alice);
            ids[i] = engine.commit(hash);

            vm.warp(block.timestamp + 6 minutes);

            vm.prank(alice);
            engine.reveal(ids[i], pred, salt);

            oracle.setPrice(ETH_USD, 4500e18, resolveTime);
            vm.warp(resolveTime + 1);
        }

        // Keeper batch-resolves all 5
        uint256 keeperBalBefore = keeper.balance;
        vm.prank(keeper);
        engine.batchResolve(ids);

        // Keeper earned bounties
        uint256 bountyPerResolve = engine.resolveBounty();
        uint256 expectedBounty = bountyPerResolve * 5;
        assertEq(keeper.balance - keeperBalBefore, expectedBounty);

        // All 5 resolved
        assertEq(engine.predictorResolvedCount(alice), 5);
    }

    // ─── Edge case: pass trading after predictor goes cold ───────────

    function test_passValueAfterPredictorStopsPosting() public {
        // Alice builds track record
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 80, keccak256("s1"));
        _commitRevealResolve(alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4200e18, 4500e18, 80, keccak256("s2"));

        // Alice creates pass
        vm.prank(alice);
        uint256 passId = market.createPass(3, 0.1 ether);

        // Bob buys it
        vm.prank(bob);
        market.buyPass{value: 0.1 ether}(passId);

        // Alice makes one more prediction, Bob redeems
        uint256 pred = _commitRevealResolve(
            alice, ETH_USD, PredictionEngine.Direction.ABOVE, 4800e18, 4900e18, 75, keccak256("s3")
        );
        vm.prank(bob);
        market.redeemPrediction(passId, pred);

        // Bob still has 2 remaining redemptions even if Alice stops posting
        assertEq(market.getRemainingRedemptions(passId), 2);

        // Bob can still list and sell the remaining pass on secondary market
        vm.prank(bob);
        uint256 listingId = market.listPass(passId, 0.05 ether);

        vm.prank(carol);
        market.fillOrder{value: 0.05 ether}(listingId);

        assertEq(market.balanceOf(carol, passId), 1);
        assertEq(market.getRemainingRedemptions(passId), 2);
    }
}
