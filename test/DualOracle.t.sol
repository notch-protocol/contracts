// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {DualOracle} from "../src/oracles/DualOracle.sol";
import {IOracle} from "../src/interfaces/IOracle.sol";
import {MockOracle} from "./MockOracle.sol";

/// @notice A mock oracle that always reverts, for testing fallback behavior
contract RevertingOracle is IOracle {
    function getPrice(bytes32) external pure override returns (uint256, uint256) {
        revert("oracle down");
    }

    function getPriceAt(bytes32, uint256) external pure override returns (uint256, uint256) {
        revert("oracle down");
    }

    function isFeedAvailable(bytes32, uint256) external pure override returns (bool) {
        revert("oracle down");
    }
}

contract DualOracleTest is Test {
    DualOracle public dual;
    MockOracle public primaryOracle;
    MockOracle public fallbackOracle;

    bytes32 public constant ETH_USD = keccak256("ETH/USD");
    bytes32 public constant BTC_USD = keccak256("BTC/USD");

    function setUp() public {
        vm.warp(1_000_000); // realistic timestamp to avoid underflow
        primaryOracle = new MockOracle();
        fallbackOracle = new MockOracle();
        dual = new DualOracle(IOracle(address(primaryOracle)), IOracle(address(fallbackOracle)));
    }

    // ─── getPrice ─────────────────────────────────────────────────────

    function test_getPrice_returnsPrimaryWhenFresh() public {
        primaryOracle.setPrice(ETH_USD, 2000e18, block.timestamp);
        fallbackOracle.setPrice(ETH_USD, 1999e18, block.timestamp);

        (uint256 price, uint256 ts) = dual.getPrice(ETH_USD);

        assertEq(price, 2000e18, "should return primary price");
        assertEq(ts, block.timestamp, "should return primary timestamp");
    }

    function test_getPrice_fallsBackWhenPrimaryStale() public {
        // Primary data is 10 minutes old (past the 5-minute staleness threshold)
        uint256 staleTime = block.timestamp - 10 minutes;
        primaryOracle.setPrice(ETH_USD, 2000e18, staleTime);
        fallbackOracle.setPrice(ETH_USD, 2050e18, block.timestamp);

        (uint256 price, uint256 ts) = dual.getPrice(ETH_USD);

        assertEq(price, 2050e18, "should fall back to secondary price");
        assertEq(ts, block.timestamp, "should return fallback timestamp");
    }

    function test_getPrice_fallsBackWhenPrimaryReverts() public {
        // Primary has no data for this asset (returns 0,0)
        fallbackOracle.setPrice(ETH_USD, 1800e18, block.timestamp);

        // MockOracle returns (0,0) for unregistered assets, which triggers fallback
        (uint256 price, uint256 ts) = dual.getPrice(ETH_USD);

        assertEq(price, 1800e18, "should fall back when primary returns zero");
        assertEq(ts, block.timestamp);
    }

    function test_getPrice_fallsBackWhenPrimaryContractReverts() public {
        RevertingOracle reverting = new RevertingOracle();
        DualOracle dualWithReverting =
            new DualOracle(IOracle(address(reverting)), IOracle(address(fallbackOracle)));

        fallbackOracle.setPrice(ETH_USD, 1750e18, block.timestamp);

        (uint256 price, uint256 ts) = dualWithReverting.getPrice(ETH_USD);

        assertEq(price, 1750e18, "should fall back when primary reverts");
        assertEq(ts, block.timestamp);
    }

    function test_getPrice_revertsBothFailed() public {
        // Neither oracle has data
        vm.expectRevert(abi.encodeWithSelector(DualOracle.BothOraclesFailed.selector, ETH_USD));
        dual.getPrice(ETH_USD);
    }

    function test_getPrice_revertsBothRevert() public {
        RevertingOracle rev1 = new RevertingOracle();
        RevertingOracle rev2 = new RevertingOracle();
        DualOracle bothReverts = new DualOracle(IOracle(address(rev1)), IOracle(address(rev2)));

        vm.expectRevert(abi.encodeWithSelector(DualOracle.BothOraclesFailed.selector, ETH_USD));
        bothReverts.getPrice(ETH_USD);
    }

    // ─── getPriceAt ───────────────────────────────────────────────────

    function test_getPriceAt_returnsPrimary() public {
        uint256 target = block.timestamp - 1 hours;
        primaryOracle.setPrice(ETH_USD, 1900e18, target);
        fallbackOracle.setPrice(ETH_USD, 1850e18, target);

        (uint256 price, uint256 ts) = dual.getPriceAt(ETH_USD, target);

        assertEq(price, 1900e18, "should return primary historical price");
        assertEq(ts, target);
    }

    function test_getPriceAt_fallsBackWhenPrimaryReturnsZero() public {
        uint256 target = block.timestamp - 1 hours;
        // Primary has no data for this asset
        fallbackOracle.setPrice(ETH_USD, 1850e18, target);

        (uint256 price, uint256 ts) = dual.getPriceAt(ETH_USD, target);

        assertEq(price, 1850e18, "should fall back on getPriceAt");
        assertEq(ts, target);
    }

    function test_getPriceAt_fallsBackWhenPrimaryReverts() public {
        RevertingOracle reverting = new RevertingOracle();
        DualOracle dualWithReverting =
            new DualOracle(IOracle(address(reverting)), IOracle(address(fallbackOracle)));

        uint256 target = block.timestamp - 30 minutes;
        fallbackOracle.setPrice(ETH_USD, 1920e18, target);

        (uint256 price, uint256 ts) = dualWithReverting.getPriceAt(ETH_USD, target);

        assertEq(price, 1920e18);
        assertEq(ts, target);
    }

    function test_getPriceAt_revertsBothFailed() public {
        vm.expectRevert(abi.encodeWithSelector(DualOracle.BothOraclesFailed.selector, ETH_USD));
        dual.getPriceAt(ETH_USD, block.timestamp - 1 hours);
    }

    // ─── isFeedAvailable ──────────────────────────────────────────────

    function test_isFeedAvailable_trueWhenPrimaryFresh() public {
        primaryOracle.setPrice(ETH_USD, 2000e18, block.timestamp);

        assertTrue(dual.isFeedAvailable(ETH_USD, 5 minutes));
    }

    function test_isFeedAvailable_trueWhenOnlyFallbackFresh() public {
        // Primary is stale, fallback is fresh
        primaryOracle.setPrice(ETH_USD, 2000e18, block.timestamp - 10 minutes);
        fallbackOracle.setPrice(ETH_USD, 2000e18, block.timestamp);

        assertTrue(dual.isFeedAvailable(ETH_USD, 5 minutes));
    }

    function test_isFeedAvailable_falseWhenBothStale() public {
        primaryOracle.setPrice(ETH_USD, 2000e18, block.timestamp - 10 minutes);
        fallbackOracle.setPrice(ETH_USD, 2000e18, block.timestamp - 10 minutes);

        assertFalse(dual.isFeedAvailable(ETH_USD, 5 minutes));
    }

    function test_isFeedAvailable_falseWhenNeitherRegistered() public {
        assertFalse(dual.isFeedAvailable(ETH_USD, 5 minutes));
    }

    function test_isFeedAvailable_trueWhenPrimaryRevertsButFallbackFresh() public {
        RevertingOracle reverting = new RevertingOracle();
        DualOracle dualWithReverting =
            new DualOracle(IOracle(address(reverting)), IOracle(address(fallbackOracle)));

        fallbackOracle.setPrice(ETH_USD, 2000e18, block.timestamp);

        assertTrue(dualWithReverting.isFeedAvailable(ETH_USD, 5 minutes));
    }

    // ─── Staleness threshold configuration ────────────────────────────

    function test_configurableStalenessThreshold() public {
        // Set a 10-minute staleness threshold
        dual.setStalenessThreshold(10 minutes);
        assertEq(dual.stalenessThreshold(), 10 minutes);

        // Primary data is 7 minutes old — still within 10m threshold
        uint256 sevenMinAgo = block.timestamp - 7 minutes;
        primaryOracle.setPrice(ETH_USD, 2000e18, sevenMinAgo);
        fallbackOracle.setPrice(ETH_USD, 1500e18, block.timestamp);

        (uint256 price,) = dual.getPrice(ETH_USD);
        assertEq(price, 2000e18, "should use primary within custom threshold");
    }

    function test_customThresholdFallsBackCorrectly() public {
        // Set a tight 1-minute threshold
        dual.setStalenessThreshold(1 minutes);

        // Primary is 2 minutes old — stale under the 1m threshold
        uint256 twoMinAgo = block.timestamp - 2 minutes;
        primaryOracle.setPrice(ETH_USD, 2000e18, twoMinAgo);
        fallbackOracle.setPrice(ETH_USD, 2100e18, block.timestamp);

        (uint256 price,) = dual.getPrice(ETH_USD);
        assertEq(price, 2100e18, "should fall back with tight threshold");
    }

    // ─── Admin ────────────────────────────────────────────────────────

    function test_onlyOwnerCanSetPrimary() public {
        address nonOwner = makeAddr("nonOwner");
        vm.prank(nonOwner);
        vm.expectRevert(DualOracle.NotOwner.selector);
        dual.setPrimary(IOracle(address(fallbackOracle)));
    }

    function test_onlyOwnerCanSetFallback() public {
        address nonOwner = makeAddr("nonOwner");
        vm.prank(nonOwner);
        vm.expectRevert(DualOracle.NotOwner.selector);
        dual.setFallback(IOracle(address(primaryOracle)));
    }

    function test_onlyOwnerCanSetStalenessThreshold() public {
        address nonOwner = makeAddr("nonOwner");
        vm.prank(nonOwner);
        vm.expectRevert(DualOracle.NotOwner.selector);
        dual.setStalenessThreshold(10 minutes);
    }

    function test_cannotSetZeroAddressPrimary() public {
        vm.expectRevert(DualOracle.ZeroAddress.selector);
        dual.setPrimary(IOracle(address(0)));
    }

    function test_cannotSetZeroAddressFallback() public {
        vm.expectRevert(DualOracle.ZeroAddress.selector);
        dual.setFallback(IOracle(address(0)));
    }

    function test_transferOwnership() public {
        address newOwner = makeAddr("newOwner");
        dual.transferOwnership(newOwner);
        assertEq(dual.owner(), newOwner);

        // Old owner can no longer call admin functions
        vm.expectRevert(DualOracle.NotOwner.selector);
        dual.setStalenessThreshold(1 minutes);
    }

    // ─── Constructor validation ───────────────────────────────────────

    function test_constructorRejectsZeroPrimary() public {
        vm.expectRevert(DualOracle.ZeroAddress.selector);
        new DualOracle(IOracle(address(0)), IOracle(address(fallbackOracle)));
    }

    function test_constructorRejectsZeroFallback() public {
        vm.expectRevert(DualOracle.ZeroAddress.selector);
        new DualOracle(IOracle(address(primaryOracle)), IOracle(address(0)));
    }

    // ─── Multiple assets ──────────────────────────────────────────────

    function test_multipleAssetsFallbackIndependently() public {
        // ETH/USD: primary fresh, BTC/USD: primary stale
        primaryOracle.setPrice(ETH_USD, 2000e18, block.timestamp);
        primaryOracle.setPrice(BTC_USD, 40000e18, block.timestamp - 10 minutes);
        fallbackOracle.setPrice(BTC_USD, 41000e18, block.timestamp);

        (uint256 ethPrice,) = dual.getPrice(ETH_USD);
        (uint256 btcPrice,) = dual.getPrice(BTC_USD);

        assertEq(ethPrice, 2000e18, "ETH should come from primary");
        assertEq(btcPrice, 41000e18, "BTC should fall back to secondary");
    }
}
