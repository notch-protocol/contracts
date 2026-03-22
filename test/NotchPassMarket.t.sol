// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {NotchPassMarket} from "../src/core/NotchPassMarket.sol";
import {NotchScore} from "../src/core/NotchScore.sol";
import {INotchPass} from "../src/interfaces/INotchPass.sol";

contract NotchPassMarketTest is Test {
    NotchPassMarket public market;
    NotchScore public score;

    address public treasury = makeAddr("treasury");
    address public predictor = makeAddr("predictor");
    address public buyer = makeAddr("buyer");
    address public buyer2 = makeAddr("buyer2");

    uint256 public constant PASS_PRICE = 0.1 ether;
    uint256 public constant NUM_PREDICTIONS = 10;

    function setUp() public {
        // Deploy with zero-address score registry (no min score required)
        score = new NotchScore(address(0));
        market = new NotchPassMarket(treasury, address(score));

        vm.deal(buyer, 10 ether);
        vm.deal(buyer2, 10 ether);
        vm.deal(predictor, 1 ether);
    }

    // ─── Helpers ─────────────────────────────────────────────────────

    function _createPass() internal returns (uint256 passId) {
        vm.prank(predictor);
        passId = market.createPass(NUM_PREDICTIONS, PASS_PRICE);
    }

    function _createAndBuyPass() internal returns (uint256 passId) {
        passId = _createPass();
        vm.prank(buyer);
        market.buyPass{value: PASS_PRICE}(passId);
    }

    // ─── Pass Creation ───────────────────────────────────────────────

    function test_createPass_basic() public {
        vm.prank(predictor);
        uint256 id = market.createPass(10, PASS_PRICE);

        assertEq(id, 1);
        (address p, uint256 total, uint256 redeemed, uint256 price, uint256 createdAt, bool active) =
            market.passes(id);
        assertEq(p, predictor);
        assertEq(total, 10);
        assertEq(redeemed, 0);
        assertEq(price, PASS_PRICE);
        assertGt(createdAt, 0);
        assertTrue(active);

        // Predictor holds the token
        assertEq(market.balanceOf(predictor, id), 1);
    }

    function test_createPass_incrementsId() public {
        vm.startPrank(predictor);
        uint256 id1 = market.createPass(5, PASS_PRICE);
        uint256 id2 = market.createPass(10, PASS_PRICE);
        vm.stopPrank();

        assertEq(id1, 1);
        assertEq(id2, 2);
    }

    function test_createPass_invalidCount_reverts() public {
        vm.prank(predictor);
        vm.expectRevert(NotchPassMarket.InvalidPredictionCount.selector);
        market.createPass(0, PASS_PRICE);

        vm.prank(predictor);
        vm.expectRevert(NotchPassMarket.InvalidPredictionCount.selector);
        market.createPass(1001, PASS_PRICE);
    }

    function test_createPass_zeroPrice_reverts() public {
        vm.prank(predictor);
        vm.expectRevert(NotchPassMarket.PriceCannotBeZero.selector);
        market.createPass(10, 0);
    }

    function test_createPass_trackedInPredictorPasses() public {
        vm.startPrank(predictor);
        market.createPass(5, PASS_PRICE);
        market.createPass(10, PASS_PRICE);
        vm.stopPrank();

        uint256[] memory ids = market.getPredictorPasses(predictor);
        assertEq(ids.length, 2);
        assertEq(ids[0], 1);
        assertEq(ids[1], 2);
    }

    // ─── Primary Market (buyPass) ────────────────────────────────────

    function test_buyPass_basic() public {
        uint256 passId = _createPass();
        uint256 predictorBalBefore = predictor.balance;

        vm.prank(buyer);
        market.buyPass{value: PASS_PRICE}(passId);

        // Buyer holds token
        assertEq(market.balanceOf(buyer, passId), 1);
        assertEq(market.balanceOf(predictor, passId), 0);

        // Predictor received payment minus fee
        uint256 fee = (PASS_PRICE * 250) / 10_000;
        uint256 expectedProceeds = PASS_PRICE - fee;
        assertEq(predictor.balance - predictorBalBefore, expectedProceeds);

        // Fee accumulated
        assertEq(market.accumulatedFees(), fee);
    }

    function test_buyPass_insufficientPayment_reverts() public {
        uint256 passId = _createPass();

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(NotchPassMarket.InsufficientPayment.selector, PASS_PRICE, 0.01 ether));
        market.buyPass{value: 0.01 ether}(passId);
    }

    function test_buyPass_excessRefunded() public {
        uint256 passId = _createPass();
        uint256 overpay = PASS_PRICE + 0.5 ether;
        uint256 buyerBalBefore = buyer.balance;

        vm.prank(buyer);
        market.buyPass{value: overpay}(passId);

        // Buyer should have been refunded the excess
        uint256 spent = buyerBalBefore - buyer.balance;
        assertEq(spent, PASS_PRICE);
    }

    function test_buyPass_notFound_reverts() public {
        vm.prank(buyer);
        vm.expectRevert(NotchPassMarket.PassNotFound.selector);
        market.buyPass{value: PASS_PRICE}(999);
    }

    // ─── Secondary Market (list + fill) ──────────────────────────────

    function test_listAndFill_basic() public {
        uint256 passId = _createAndBuyPass();
        uint256 resalePrice = 0.2 ether;

        // Buyer lists pass
        vm.prank(buyer);
        uint256 listingId = market.listPass(passId, resalePrice);

        assertEq(listingId, 1);
        (uint256 lPassId, address seller, uint256 lPrice, bool active) = market.listings(listingId);
        assertEq(lPassId, passId);
        assertEq(seller, buyer);
        assertEq(lPrice, resalePrice);
        assertTrue(active);

        // Buyer2 fills the order
        uint256 buyerBalBefore = buyer.balance;
        vm.prank(buyer2);
        market.fillOrder{value: resalePrice}(listingId);

        // Buyer2 holds the pass
        assertEq(market.balanceOf(buyer2, passId), 1);
        assertEq(market.balanceOf(buyer, passId), 0);

        // Buyer got paid minus fee
        uint256 fee = (resalePrice * 250) / 10_000;
        assertEq(buyer.balance - buyerBalBefore, resalePrice - fee);

        // Listing is no longer active
        (,,, bool stillActive) = market.listings(listingId);
        assertFalse(stillActive);
    }

    function test_cancelListing() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer);
        uint256 listingId = market.listPass(passId, 0.2 ether);

        vm.prank(buyer);
        market.cancelListing(listingId);

        (,,, bool active) = market.listings(listingId);
        assertFalse(active);
    }

    function test_cancelListing_notSeller_reverts() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer);
        uint256 listingId = market.listPass(passId, 0.2 ether);

        vm.prank(buyer2);
        vm.expectRevert(NotchPassMarket.NotListingSeller.selector);
        market.cancelListing(listingId);
    }

    function test_fillOrder_cancelledListing_reverts() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer);
        uint256 listingId = market.listPass(passId, 0.2 ether);
        vm.prank(buyer);
        market.cancelListing(listingId);

        vm.prank(buyer2);
        vm.expectRevert(NotchPassMarket.ListingNotActive.selector);
        market.fillOrder{value: 0.2 ether}(listingId);
    }

    function test_fillOrder_ownListing_reverts() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer);
        uint256 listingId = market.listPass(passId, 0.2 ether);

        vm.prank(buyer);
        vm.expectRevert(NotchPassMarket.CannotBuyOwnListing.selector);
        market.fillOrder{value: 0.2 ether}(listingId);
    }

    function test_listPass_nonHolder_reverts() public {
        uint256 passId = _createAndBuyPass();

        // buyer2 doesn't hold the pass
        vm.prank(buyer2);
        vm.expectRevert(NotchPassMarket.NotPassHolder.selector);
        market.listPass(passId, 0.1 ether);
    }

    // ─── Redemption ──────────────────────────────────────────────────

    function test_redeemPrediction_basic() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer);
        market.redeemPrediction(passId, 42);

        assertEq(market.getRemainingRedemptions(passId), NUM_PREDICTIONS - 1);
        assertTrue(market.isPredictionRedeemed(passId, 42));

        uint256[] memory redemptions = market.getPassRedemptions(passId);
        assertEq(redemptions.length, 1);
        assertEq(redemptions[0], 42);
    }

    function test_redeemPrediction_doubleRedeem_reverts() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer);
        market.redeemPrediction(passId, 42);

        vm.prank(buyer);
        vm.expectRevert(NotchPassMarket.AlreadyRedeemed.selector);
        market.redeemPrediction(passId, 42);
    }

    function test_redeemPrediction_nonHolder_reverts() public {
        uint256 passId = _createAndBuyPass();

        vm.prank(buyer2);
        vm.expectRevert(NotchPassMarket.NotPassHolder.selector);
        market.redeemPrediction(passId, 42);
    }

    function test_redeemPrediction_fullyRedeemed_deactivates() public {
        // Create a pass with only 2 predictions
        vm.prank(predictor);
        uint256 passId = market.createPass(2, PASS_PRICE);
        vm.prank(buyer);
        market.buyPass{value: PASS_PRICE}(passId);

        vm.startPrank(buyer);
        market.redeemPrediction(passId, 1);
        market.redeemPrediction(passId, 2);
        vm.stopPrank();

        assertEq(market.getRemainingRedemptions(passId), 0);

        // Pass is now inactive
        (,,,,, bool active) = market.passes(passId);
        assertFalse(active);

        // Can't redeem more
        vm.prank(buyer);
        vm.expectRevert(NotchPassMarket.PassNotActive.selector);
        market.redeemPrediction(passId, 3);
    }

    // ─── Fee Withdrawal ──────────────────────────────────────────────

    function test_withdrawFees() public {
        _createAndBuyPass();

        uint256 fees = market.accumulatedFees();
        assertGt(fees, 0);

        uint256 treasuryBalBefore = treasury.balance;
        market.withdrawFees();

        assertEq(treasury.balance - treasuryBalBefore, fees);
        assertEq(market.accumulatedFees(), 0);
    }

    function test_withdrawFees_noFees() public {
        // Should not revert, just no-op
        market.withdrawFees();
    }

    // ─── Protocol Fee Math ───────────────────────────────────────────

    function test_feeAccumulation_multipleTradesP() public {
        // Primary sale
        uint256 passId = _createAndBuyPass();
        uint256 primaryFee = (PASS_PRICE * 250) / 10_000;

        // Secondary sale
        uint256 resalePrice = 0.3 ether;
        vm.prank(buyer);
        uint256 listingId = market.listPass(passId, resalePrice);
        vm.prank(buyer2);
        market.fillOrder{value: resalePrice}(listingId);

        uint256 secondaryFee = (resalePrice * 250) / 10_000;
        assertEq(market.accumulatedFees(), primaryFee + secondaryFee);
    }

    // ─── Min Score Gating ────────────────────────────────────────────

    function test_minScore_blocksLowScorePredictors() public {
        // Set min score
        market.setMinScoreToCreatePass(0.5e18);

        // Predictor has no predictions → score = 0
        vm.prank(predictor);
        vm.expectRevert();
        market.createPass(10, PASS_PRICE);
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function test_onlyOwner_setTreasury() public {
        vm.prank(buyer);
        vm.expectRevert(NotchPassMarket.NotOwner.selector);
        market.setTreasury(address(0x1));
    }

    function test_owner_setTreasury() public {
        market.setTreasury(address(0x1));
        assertEq(market.treasury(), address(0x1));
    }
}
