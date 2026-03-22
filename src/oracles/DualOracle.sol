// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IOracle} from "../interfaces/IOracle.sol";

/// @title DualOracle — Combines two IOracle sources with automatic fallback
/// @notice Tries the primary oracle first. If it reverts or returns stale data,
///         falls back to the secondary oracle. Useful for Chainlink + Pyth resilience.
contract DualOracle is IOracle {
    // ─── State ───────────────────────────────────────────────────────

    address public owner;
    IOracle public primary;
    IOracle public fallbackOracle;

    /// @notice Maximum acceptable age of a price before it's considered stale
    uint256 public stalenessThreshold = 5 minutes;

    // ─── Events ──────────────────────────────────────────────────────

    event PrimaryUpdated(address indexed oldPrimary, address indexed newPrimary);
    event FallbackUpdated(address indexed oldFallback, address indexed newFallback);
    event StalenessThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);

    // ─── Errors ──────────────────────────────────────────────────────

    error NotOwner();
    error BothOraclesFailed(bytes32 asset);
    error ZeroAddress();

    // ─── Modifiers ───────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ─── Constructor ─────────────────────────────────────────────────

    /// @param _primary The primary oracle (e.g., ChainlinkAdapter)
    /// @param _fallback The fallback oracle (e.g., PythAdapter)
    constructor(IOracle _primary, IOracle _fallback) {
        if (address(_primary) == address(0)) revert ZeroAddress();
        if (address(_fallback) == address(0)) revert ZeroAddress();

        primary = _primary;
        fallbackOracle = _fallback;
        owner = msg.sender;
    }

    // ─── IOracle Implementation ──────────────────────────────────────

    /// @notice Get the latest price. Tries primary first; if it reverts or returns
    ///         stale data (older than stalenessThreshold), falls back to secondary.
    function getPrice(bytes32 asset) external view override returns (uint256 price, uint256 timestamp) {
        // Try primary
        try primary.getPrice(asset) returns (uint256 p, uint256 ts) {
            if (p > 0 && ts > 0 && block.timestamp >= ts && (block.timestamp - ts) <= stalenessThreshold) {
                return (p, ts);
            }
        } catch {}

        // Try fallback
        try fallbackOracle.getPrice(asset) returns (uint256 p, uint256 ts) {
            if (p > 0 && ts > 0) {
                return (p, ts);
            }
        } catch {}

        revert BothOraclesFailed(asset);
    }

    /// @notice Get the price at or nearest to a specific timestamp.
    ///         Tries primary first, falls back to secondary on failure.
    function getPriceAt(bytes32 asset, uint256 targetTimestamp)
        external
        view
        override
        returns (uint256 price, uint256 timestamp)
    {
        // Try primary
        try primary.getPriceAt(asset, targetTimestamp) returns (uint256 p, uint256 ts) {
            if (p > 0 && ts > 0) {
                return (p, ts);
            }
        } catch {}

        // Try fallback
        try fallbackOracle.getPriceAt(asset, targetTimestamp) returns (uint256 p, uint256 ts) {
            if (p > 0 && ts > 0) {
                return (p, ts);
            }
        } catch {}

        revert BothOraclesFailed(asset);
    }

    /// @notice Returns true if either oracle has fresh data for the asset
    function isFeedAvailable(bytes32 asset, uint256 maxStaleness) external view override returns (bool) {
        // Check primary
        try primary.isFeedAvailable(asset, maxStaleness) returns (bool available) {
            if (available) return true;
        } catch {}

        // Check fallback
        try fallbackOracle.isFeedAvailable(asset, maxStaleness) returns (bool available) {
            if (available) return true;
        } catch {}

        return false;
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function setPrimary(IOracle _primary) external onlyOwner {
        if (address(_primary) == address(0)) revert ZeroAddress();
        emit PrimaryUpdated(address(primary), address(_primary));
        primary = _primary;
    }

    function setFallback(IOracle _fallback) external onlyOwner {
        if (address(_fallback) == address(0)) revert ZeroAddress();
        emit FallbackUpdated(address(fallbackOracle), address(_fallback));
        fallbackOracle = _fallback;
    }

    function setStalenessThreshold(uint256 _threshold) external onlyOwner {
        emit StalenessThresholdUpdated(stalenessThreshold, _threshold);
        stalenessThreshold = _threshold;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }
}
