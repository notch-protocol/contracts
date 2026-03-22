// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IOracle} from "../src/interfaces/IOracle.sol";

/// @notice Controllable mock oracle for testing
contract MockOracle is IOracle {
    mapping(bytes32 => mapping(uint256 => uint256)) public prices; // asset => timestamp => price
    mapping(bytes32 => uint256) public latestPrices;
    mapping(bytes32 => uint256) public latestTimestamps;

    function setPrice(bytes32 asset, uint256 price, uint256 timestamp) external {
        prices[asset][timestamp] = price;
        latestPrices[asset] = price;
        latestTimestamps[asset] = timestamp;
    }

    function getPrice(bytes32 asset) external view override returns (uint256 price, uint256 timestamp) {
        return (latestPrices[asset], latestTimestamps[asset]);
    }

    function getPriceAt(bytes32 asset, uint256 targetTimestamp)
        external
        view
        override
        returns (uint256 price, uint256 timestamp)
    {
        uint256 p = prices[asset][targetTimestamp];
        if (p != 0) return (p, targetTimestamp);
        // Fallback to latest if exact timestamp not set
        return (latestPrices[asset], latestTimestamps[asset]);
    }

    function isFeedAvailable(bytes32 asset, uint256 maxStaleness) external view override returns (bool) {
        uint256 ts = latestTimestamps[asset];
        if (ts == 0) return false;
        return (block.timestamp - ts) <= maxStaleness;
    }
}
