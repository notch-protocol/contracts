// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title INotchPass — Notch Pass token and marketplace interface
interface INotchPass {
    struct Pass {
        address predictor;       // The predictor whose predictions this pass grants access to
        uint256 totalPredictions; // Total predictions included in this pass
        uint256 redeemed;        // Number of predictions already redeemed
        uint256 price;           // Initial price in wei
        uint256 createdAt;
        bool active;             // Whether the pass is still valid
    }

    struct Listing {
        uint256 passId;
        address seller;
        uint256 price;
        bool active;
    }

    event PassCreated(uint256 indexed passId, address indexed predictor, uint256 numPredictions, uint256 price);
    event PassPurchased(uint256 indexed passId, address indexed buyer, address indexed seller, uint256 price);
    event PassListed(uint256 indexed listingId, uint256 indexed passId, address indexed seller, uint256 price);
    event ListingCancelled(uint256 indexed listingId);
    event ListingFilled(uint256 indexed listingId, address indexed buyer, uint256 price);
    event PredictionRedeemed(uint256 indexed passId, address indexed holder, uint256 predictionId);
}
