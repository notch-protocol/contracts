// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {INotchPass} from "../interfaces/INotchPass.sol";
import {INotchScore} from "../interfaces/INotchScore.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @title NotchPassMarket — ERC-1155 marketplace for prediction access passes
/// @notice Predictors create passes granting access to N future predictions.
///         Passes are tradeable on the built-in secondary marketplace.
///         Protocol takes a 2.5% fee on all trades.
contract NotchPassMarket is ERC1155, INotchPass, ReentrancyGuard, Pausable {
    // ─── Constants ───────────────────────────────────────────────────

    uint256 public constant PROTOCOL_FEE_BPS = 250; // 2.5%
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant MIN_PASS_PREDICTIONS = 1;
    uint256 public constant MAX_PASS_PREDICTIONS = 1000;

    // ─── State ───────────────────────────────────────────────────────

    address public owner;
    address public treasury;
    INotchScore public scoreRegistry;

    uint256 public nextPassId;
    uint256 public nextListingId;

    mapping(uint256 => Pass) public passes;
    mapping(uint256 => Listing) public listings;

    // Predictor → list of pass IDs they've created
    mapping(address => uint256[]) public predictorPasses;

    // PassId → predictionIds that have been redeemed against it
    mapping(uint256 => uint256[]) public passRedemptions;

    // Track which prediction IDs a pass holder has redeemed (passId → predictionId → bool)
    mapping(uint256 => mapping(uint256 => bool)) public isRedeemed;

    // Minimum Notch Score required to create passes (0 = no minimum)
    uint256 public minScoreToCreatePass;

    // Accumulated fees not yet withdrawn
    uint256 public accumulatedFees;

    // ─── Errors ──────────────────────────────────────────────────────

    error NotOwner();
    error InvalidPredictionCount();
    error PriceCannotBeZero();
    error InsufficientPayment(uint256 required, uint256 sent);
    error PassNotFound();
    error PassNotActive();
    error PassFullyRedeemed();
    error AlreadyRedeemed();
    error NotPassHolder();
    error ListingNotFound();
    error ListingNotActive();
    error CannotBuyOwnListing();
    error NotListingSeller();
    error InsufficientScore(uint256 required, uint256 actual);
    error TransferFailed();
    error NoPasses();

    // ─── Modifiers ───────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _treasury, address _scoreRegistry) ERC1155("") {
        owner = msg.sender;
        treasury = _treasury;
        scoreRegistry = INotchScore(_scoreRegistry);
    }

    // ─── Pass Creation (Primary Market) ──────────────────────────────

    /// @notice Predictor creates a new pass for sale.
    /// @param numPredictions Number of predictions this pass grants access to
    /// @param price Price in wei for the initial sale
    /// @return passId The new pass token ID
    function createPass(uint256 numPredictions, uint256 price) external whenNotPaused returns (uint256 passId) {
        if (numPredictions < MIN_PASS_PREDICTIONS || numPredictions > MAX_PASS_PREDICTIONS) {
            revert InvalidPredictionCount();
        }
        if (price == 0) revert PriceCannotBeZero();

        // Check minimum score if set
        if (minScoreToCreatePass > 0 && address(scoreRegistry) != address(0)) {
            uint256 currentScore = scoreRegistry.getScore(msg.sender);
            if (currentScore < minScoreToCreatePass) {
                revert InsufficientScore(minScoreToCreatePass, currentScore);
            }
        }

        passId = ++nextPassId;

        passes[passId] = Pass({
            predictor: msg.sender,
            totalPredictions: numPredictions,
            redeemed: 0,
            price: price,
            createdAt: block.timestamp,
            active: true
        });

        predictorPasses[msg.sender].push(passId);

        // Mint 1 token to the predictor (they can sell it via buyPass or list it)
        _mint(msg.sender, passId, 1, "");

        emit PassCreated(passId, msg.sender, numPredictions, price);
    }

    /// @notice Buy a pass directly from the predictor at the set price.
    /// @param passId The pass to buy
    function buyPass(uint256 passId) external payable nonReentrant whenNotPaused {
        Pass storage pass = passes[passId];
        if (pass.predictor == address(0)) revert PassNotFound();
        if (!pass.active) revert PassNotActive();

        uint256 price = pass.price;
        if (msg.value < price) revert InsufficientPayment(price, msg.value);

        // Calculate fee
        uint256 fee = (price * PROTOCOL_FEE_BPS) / BPS_DENOMINATOR;
        uint256 sellerProceeds = price - fee;

        // Transfer pass from predictor to buyer
        address predictor = pass.predictor;
        _safeTransferFrom(predictor, msg.sender, passId, 1, "");

        // Pay predictor
        (bool sent,) = predictor.call{value: sellerProceeds}("");
        if (!sent) revert TransferFailed();

        // Accumulate fee
        accumulatedFees += fee;

        // Refund excess payment
        if (msg.value > price) {
            (bool refunded,) = msg.sender.call{value: msg.value - price}("");
            if (!refunded) revert TransferFailed();
        }

        emit PassPurchased(passId, msg.sender, predictor, price);
    }

    // ─── Secondary Market ────────────────────────────────────────────

    /// @notice List a pass for sale on the secondary market.
    /// @param passId The pass token to list
    /// @param price Asking price in wei
    /// @return listingId The listing ID
    function listPass(uint256 passId, uint256 price) external whenNotPaused returns (uint256 listingId) {
        if (balanceOf(msg.sender, passId) == 0) revert NotPassHolder();
        if (price == 0) revert PriceCannotBeZero();

        Pass storage pass = passes[passId];
        if (!pass.active) revert PassNotActive();

        listingId = ++nextListingId;

        listings[listingId] = Listing({
            passId: passId,
            seller: msg.sender,
            price: price,
            active: true
        });

        emit PassListed(listingId, passId, msg.sender, price);
    }

    /// @notice Cancel a listing.
    /// @param listingId The listing to cancel
    function cancelListing(uint256 listingId) external {
        Listing storage listing = listings[listingId];
        if (listing.seller == address(0)) revert ListingNotFound();
        if (!listing.active) revert ListingNotActive();
        if (listing.seller != msg.sender) revert NotListingSeller();

        listing.active = false;
        emit ListingCancelled(listingId);
    }

    /// @notice Buy a pass from the secondary market.
    /// @param listingId The listing to fill
    function fillOrder(uint256 listingId) external payable nonReentrant whenNotPaused {
        Listing storage listing = listings[listingId];
        if (listing.seller == address(0)) revert ListingNotFound();
        if (!listing.active) revert ListingNotActive();
        if (msg.sender == listing.seller) revert CannotBuyOwnListing();

        uint256 price = listing.price;
        if (msg.value < price) revert InsufficientPayment(price, msg.value);

        // Verify seller still holds the pass
        uint256 passId = listing.passId;
        if (balanceOf(listing.seller, passId) == 0) revert NotPassHolder();

        listing.active = false;

        // Calculate fee
        uint256 fee = (price * PROTOCOL_FEE_BPS) / BPS_DENOMINATOR;
        uint256 sellerProceeds = price - fee;

        // Transfer pass
        _safeTransferFrom(listing.seller, msg.sender, passId, 1, "");

        // Pay seller
        (bool sent,) = listing.seller.call{value: sellerProceeds}("");
        if (!sent) revert TransferFailed();

        // Accumulate fee
        accumulatedFees += fee;

        // Refund excess
        if (msg.value > price) {
            (bool refunded,) = msg.sender.call{value: msg.value - price}("");
            if (!refunded) revert TransferFailed();
        }

        emit ListingFilled(listingId, msg.sender, price);
    }

    // ─── Redemption ──────────────────────────────────────────────────

    /// @notice Redeem a prediction against a pass. Marks that this pass holder
    ///         has consumed one of their N allowed predictions.
    /// @param passId The pass to redeem against
    /// @param predictionId The prediction being accessed
    function redeemPrediction(uint256 passId, uint256 predictionId) external {
        if (balanceOf(msg.sender, passId) == 0) revert NotPassHolder();

        Pass storage pass = passes[passId];
        if (!pass.active) revert PassNotActive();
        if (pass.redeemed >= pass.totalPredictions) revert PassFullyRedeemed();
        if (isRedeemed[passId][predictionId]) revert AlreadyRedeemed();

        pass.redeemed++;
        isRedeemed[passId][predictionId] = true;
        passRedemptions[passId].push(predictionId);

        // Deactivate pass if fully redeemed
        if (pass.redeemed == pass.totalPredictions) {
            pass.active = false;
        }

        emit PredictionRedeemed(passId, msg.sender, predictionId);
    }

    // ─── Views ───────────────────────────────────────────────────────

    /// @notice Get all pass IDs created by a predictor
    function getPredictorPasses(address predictor) external view returns (uint256[] memory) {
        return predictorPasses[predictor];
    }

    /// @notice Get remaining redemptions on a pass
    function getRemainingRedemptions(uint256 passId) external view returns (uint256) {
        Pass storage pass = passes[passId];
        if (pass.predictor == address(0)) return 0;
        return pass.totalPredictions - pass.redeemed;
    }

    /// @notice Get all prediction IDs redeemed against a pass
    function getPassRedemptions(uint256 passId) external view returns (uint256[] memory) {
        return passRedemptions[passId];
    }

    /// @notice Check if a specific prediction has been redeemed on a pass
    function isPredictionRedeemed(uint256 passId, uint256 predictionId) external view returns (bool) {
        return isRedeemed[passId][predictionId];
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function setTreasury(address _treasury) external onlyOwner {
        treasury = _treasury;
    }

    function setScoreRegistry(address _registry) external onlyOwner {
        scoreRegistry = INotchScore(_registry);
    }

    function setMinScoreToCreatePass(uint256 _minScore) external onlyOwner {
        minScoreToCreatePass = _minScore;
    }

    /// @notice Pause the contract (emergency stop)
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Unpause the contract
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Withdraw accumulated protocol fees to treasury
    function withdrawFees() external nonReentrant {
        uint256 fees = accumulatedFees;
        if (fees == 0) return;
        accumulatedFees = 0;

        (bool sent,) = treasury.call{value: fees}("");
        if (!sent) revert TransferFailed();
    }

    /// @notice Override to allow marketplace transfers without explicit approval.
    ///         The contract itself acts as an operator for listed passes.
    function isApprovedForAll(address account, address operator) public view override returns (bool) {
        // Allow this contract to transfer tokens for marketplace operations
        if (operator == address(this)) return true;
        return super.isApprovedForAll(account, operator);
    }

    receive() external payable {}
}
