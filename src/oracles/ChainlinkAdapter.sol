// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IOracle} from "../interfaces/IOracle.sol";
import {AggregatorV3Interface} from
    "chainlink-brownie-contracts/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";

/// @title ChainlinkAdapter — Adapts Chainlink price feeds to IOracle
/// @notice Maps asset hashes (e.g., keccak256("ETH/USD")) to Chainlink AggregatorV3 feeds.
///         Normalizes all prices to 18-decimal fixed point regardless of feed decimals.
contract ChainlinkAdapter is IOracle {
    // ─── State ───────────────────────────────────────────────────────

    address public owner;

    /// @notice asset hash → Chainlink feed address
    mapping(bytes32 => address) public feeds;

    /// @notice asset hash → human-readable pair string (for convenience)
    mapping(bytes32 => string) public pairNames;

    /// @notice Default maximum staleness for price feeds (5 minutes)
    uint256 public defaultMaxStaleness = 5 minutes;

    // ─── Events ──────────────────────────────────────────────────────

    event FeedRegistered(bytes32 indexed asset, address feed, string pairName);
    event FeedRemoved(bytes32 indexed asset);

    // ─── Errors ──────────────────────────────────────────────────────

    error NotOwner();
    error FeedNotRegistered(bytes32 asset);
    error InvalidFeedAddress();
    error StalePrice(uint256 updatedAt, uint256 threshold);
    error NegativePrice();

    // ─── Modifiers ───────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ─── Constructor ─────────────────────────────────────────────────

    constructor() {
        owner = msg.sender;
    }

    // ─── Feed Management ─────────────────────────────────────────────

    /// @notice Register a Chainlink feed for an asset pair.
    /// @param pairName Human-readable name, e.g., "ETH/USD"
    /// @param feed The Chainlink AggregatorV3Interface address
    function registerFeed(string calldata pairName, address feed) external onlyOwner {
        if (feed == address(0)) revert InvalidFeedAddress();

        bytes32 asset = keccak256(bytes(pairName));
        feeds[asset] = feed;
        pairNames[asset] = pairName;

        emit FeedRegistered(asset, feed, pairName);
    }

    /// @notice Remove a feed registration
    function removeFeed(bytes32 asset) external onlyOwner {
        delete feeds[asset];
        delete pairNames[asset];
        emit FeedRemoved(asset);
    }

    // ─── IOracle Implementation ──────────────────────────────────────

    /// @notice Get the latest price, normalized to 18 decimals
    function getPrice(bytes32 asset) external view override returns (uint256 price, uint256 timestamp) {
        address feed = feeds[asset];
        if (feed == address(0)) revert FeedNotRegistered(asset);

        AggregatorV3Interface agg = AggregatorV3Interface(feed);
        (, int256 answer,, uint256 updatedAt,) = agg.latestRoundData();

        if (answer <= 0) revert NegativePrice();

        price = _normalize(uint256(answer), agg.decimals());
        timestamp = updatedAt;
    }

    /// @notice Get price at a specific timestamp.
    /// @dev Chainlink doesn't support arbitrary historical lookups directly.
    ///      For testnet/MVP, we return the latest price if it's within an acceptable window
    ///      of the target timestamp. For production, use a Chainlink history walker or
    ///      an off-chain indexer to find the correct roundId.
    function getPriceAt(bytes32 asset, uint256 targetTimestamp)
        external
        view
        override
        returns (uint256 price, uint256 timestamp)
    {
        address feed = feeds[asset];
        if (feed == address(0)) revert FeedNotRegistered(asset);

        AggregatorV3Interface agg = AggregatorV3Interface(feed);

        // Walk back through rounds to find the closest price to targetTimestamp
        (uint80 latestRoundId, int256 latestAnswer,, uint256 latestUpdatedAt,) = agg.latestRoundData();

        // If target is in the future or very recent, use latest
        if (targetTimestamp >= latestUpdatedAt) {
            if (latestAnswer <= 0) revert NegativePrice();
            return (_normalize(uint256(latestAnswer), agg.decimals()), latestUpdatedAt);
        }

        // Walk back up to 50 rounds to find the closest price
        // Pack search state into a struct-like set of return values
        (int256 bestAnswer, uint256 bestTimestamp) =
            _walkRounds(agg, latestRoundId, latestAnswer, latestUpdatedAt, targetTimestamp);

        if (bestAnswer <= 0) revert NegativePrice();
        price = _normalize(uint256(bestAnswer), agg.decimals());
        timestamp = bestTimestamp;
    }

    /// @notice Check if a price feed is available and fresh
    function isFeedAvailable(bytes32 asset, uint256 maxStaleness) external view override returns (bool) {
        address feed = feeds[asset];
        if (feed == address(0)) return false;

        try AggregatorV3Interface(feed).latestRoundData() returns (
            uint80, int256 answer, uint256, uint256 updatedAt, uint80
        ) {
            if (answer <= 0) return false;
            return (block.timestamp - updatedAt) <= maxStaleness;
        } catch {
            return false;
        }
    }

    // ─── Internal ────────────────────────────────────────────────────

    function _walkRounds(
        AggregatorV3Interface agg,
        uint80 latestRoundId,
        int256 latestAnswer,
        uint256 latestUpdatedAt,
        uint256 targetTimestamp
    ) internal view returns (int256 bestAnswer, uint256 bestTimestamp) {
        bestAnswer = latestAnswer;
        bestTimestamp = latestUpdatedAt;
        uint256 bestDiff = _absDiff(latestUpdatedAt, targetTimestamp);
        uint80 roundId = latestRoundId;

        for (uint256 i = 0; i < 50 && roundId > 0; i++) {
            roundId--;
            try agg.getRoundData(roundId) returns (uint80, int256 answer, uint256, uint256 updatedAt, uint80) {
                if (answer <= 0 || updatedAt == 0) continue;

                uint256 diff = _absDiff(updatedAt, targetTimestamp);
                if (diff < bestDiff) {
                    bestAnswer = answer;
                    bestTimestamp = updatedAt;
                    bestDiff = diff;
                }

                if (updatedAt < targetTimestamp) break;
            } catch {
                break;
            }
        }
    }

    /// @notice Normalize a price to 18 decimals from the feed's native decimals
    function _normalize(uint256 price, uint8 feedDecimals) internal pure returns (uint256) {
        if (feedDecimals == 18) return price;
        if (feedDecimals < 18) {
            return price * (10 ** (18 - feedDecimals));
        }
        return price / (10 ** (feedDecimals - 18));
    }

    function _absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function setDefaultMaxStaleness(uint256 _maxStaleness) external onlyOwner {
        defaultMaxStaleness = _maxStaleness;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }
}
