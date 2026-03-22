// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IOracle} from "../interfaces/IOracle.sol";

/// @notice Minimal interface for Pyth Network pull-based price feeds
interface IPyth {
    struct Price {
        int64 price;
        uint64 conf;
        int32 expo;
        uint256 publishTime;
    }

    function getPriceUnsafe(bytes32 id) external view returns (Price memory price);
    function getPriceNoOlderThan(bytes32 id, uint256 age) external view returns (Price memory price);
}

/// @title PythAdapter — Adapts Pyth Network pull-based price feeds to IOracle
/// @notice Maps asset hashes (e.g., keccak256("ETH/USD")) to Pyth price IDs.
///         Normalizes Pyth's variable-exponent prices to 18-decimal fixed point.
contract PythAdapter is IOracle {
    // ─── State ───────────────────────────────────────────────────────

    address public owner;
    IPyth public immutable pyth;

    /// @notice asset hash => Pyth price feed ID
    mapping(bytes32 => bytes32) public feedIds;

    /// @notice asset hash => human-readable pair string
    mapping(bytes32 => string) public pairNames;

    /// @notice Default maximum staleness for price feeds (5 minutes)
    uint256 public defaultMaxStaleness = 5 minutes;

    // ─── Events ──────────────────────────────────────────────────────

    event FeedRegistered(bytes32 indexed asset, bytes32 pythPriceId, string pairName);
    event FeedRemoved(bytes32 indexed asset);

    // ─── Errors ──────────────────────────────────────────────────────

    error NotOwner();
    error FeedNotRegistered(bytes32 asset);
    error InvalidPriceId();
    error NegativePrice();
    error StalePrice(uint256 publishTime, uint256 threshold);

    // ─── Modifiers ───────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _pyth) {
        pyth = IPyth(_pyth);
        owner = msg.sender;
    }

    // ─── Feed Management ─────────────────────────────────────────────

    /// @notice Register a Pyth price feed for an asset pair.
    /// @param pairName Human-readable name, e.g., "ETH/USD"
    /// @param pythPriceId The Pyth price feed ID (bytes32)
    function registerFeed(string calldata pairName, bytes32 pythPriceId) external onlyOwner {
        if (pythPriceId == bytes32(0)) revert InvalidPriceId();

        bytes32 asset = keccak256(bytes(pairName));
        feedIds[asset] = pythPriceId;
        pairNames[asset] = pairName;

        emit FeedRegistered(asset, pythPriceId, pairName);
    }

    /// @notice Remove a feed registration
    function removeFeed(bytes32 asset) external onlyOwner {
        delete feedIds[asset];
        delete pairNames[asset];
        emit FeedRemoved(asset);
    }

    // ─── IOracle Implementation ──────────────────────────────────────

    /// @notice Get the latest price, normalized to 18 decimals
    function getPrice(bytes32 asset) external view override returns (uint256 price, uint256 timestamp) {
        bytes32 feedId = feedIds[asset];
        if (feedId == bytes32(0)) revert FeedNotRegistered(asset);

        IPyth.Price memory pythPrice = pyth.getPriceUnsafe(feedId);

        if (pythPrice.price <= 0) revert NegativePrice();

        price = _normalize(uint64(pythPrice.price), pythPrice.expo);
        timestamp = pythPrice.publishTime;
    }

    /// @notice Get the price at or nearest to a specific timestamp.
    /// @dev Pyth does not natively support historical lookups. We read the latest price
    ///      via getPriceUnsafe and return it; off-chain indexing is needed for true history.
    function getPriceAt(bytes32 asset, uint256 targetTimestamp)
        external
        view
        override
        returns (uint256 price, uint256 timestamp)
    {
        bytes32 feedId = feedIds[asset];
        if (feedId == bytes32(0)) revert FeedNotRegistered(asset);

        // Pyth does not support arbitrary historical queries on-chain.
        // Use the latest price and return its actual publish time.
        IPyth.Price memory pythPrice = pyth.getPriceUnsafe(feedId);

        if (pythPrice.price <= 0) revert NegativePrice();

        price = _normalize(uint64(pythPrice.price), pythPrice.expo);
        timestamp = pythPrice.publishTime;

        // Suppress unused variable warning
        targetTimestamp;
    }

    /// @notice Check if a price feed is available and fresh
    function isFeedAvailable(bytes32 asset, uint256 maxStaleness) external view override returns (bool) {
        bytes32 feedId = feedIds[asset];
        if (feedId == bytes32(0)) return false;

        try pyth.getPriceUnsafe(feedId) returns (IPyth.Price memory pythPrice) {
            if (pythPrice.price <= 0) return false;
            return (block.timestamp - pythPrice.publishTime) <= maxStaleness;
        } catch {
            return false;
        }
    }

    // ─── Internal ────────────────────────────────────────────────────

    /// @notice Normalize a Pyth price (with variable exponent) to 18-decimal fixed point.
    /// @dev Pyth prices use a signed exponent. E.g., price=31234, expo=-2 means $312.34.
    ///      We convert to 18 decimals: price * 10^(18 + expo).
    /// @param price The raw unsigned price from Pyth
    /// @param expo The signed exponent from Pyth
    function _normalize(uint64 price, int32 expo) internal pure returns (uint256) {
        int32 targetDecimals = 18;
        int32 adjustment = targetDecimals + expo;

        if (adjustment >= 0) {
            return uint256(price) * (10 ** uint32(adjustment));
        } else {
            return uint256(price) / (10 ** uint32(-adjustment));
        }
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function setDefaultMaxStaleness(uint256 _maxStaleness) external onlyOwner {
        defaultMaxStaleness = _maxStaleness;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }
}
