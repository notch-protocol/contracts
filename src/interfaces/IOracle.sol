// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IOracle — Oracle adapter interface for Notch Protocol
/// @notice Abstracts price feed sources (Chainlink, Pyth, RedStone)
interface IOracle {
    /// @notice Get the latest price for an asset pair
    /// @param asset The keccak256 hash of the asset pair string (e.g., keccak256("ETH/USD"))
    /// @return price The price in 18-decimal fixed point
    /// @return timestamp The timestamp of the price observation
    function getPrice(bytes32 asset) external view returns (uint256 price, uint256 timestamp);

    /// @notice Get the price at or nearest to a specific timestamp
    /// @param asset The asset pair hash
    /// @param targetTimestamp The desired observation time
    /// @return price The price in 18-decimal fixed point
    /// @return timestamp The actual timestamp of the observation
    function getPriceAt(bytes32 asset, uint256 targetTimestamp) external view returns (uint256 price, uint256 timestamp);

    /// @notice Check if a price feed is available and fresh
    /// @param asset The asset pair hash
    /// @param maxStaleness Maximum acceptable age in seconds
    /// @return available Whether a fresh price is available
    function isFeedAvailable(bytes32 asset, uint256 maxStaleness) external view returns (bool available);
}
