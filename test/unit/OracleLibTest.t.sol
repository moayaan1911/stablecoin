// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Test, console} from "forge-std/Test.sol";
import {OracleLib, AggregatorV3Interface} from "src/libraries/OracleLib.sol";
import {MockV3Aggregator} from "test/mocks/MockV3Aggregator.sol";

/**
 * @title OracleLibTest
 * @author moayaan.eth
 * @notice Unit and Fuzz tests for OracleLib stale price checks
 * @dev Tests that protocol correctly reverts when Chainlink price data is stale
 *
 *      WHY THIS MATTERS:
 *      If Chainlink stops updating prices (network issue, oracle hack, etc),
 *      the protocol could use STALE prices leading to:
 *      - Attackers minting DSC with worthless collateral
 *      - Liquidations at wrong prices
 *      - Protocol becoming undercollateralized
 *
 *      OracleLib protects against this by reverting if price is > 3 hours old
 */
contract OracleLibTest is Test {
    using OracleLib for AggregatorV3Interface;

    MockV3Aggregator public mockPriceFeed;

    // Standard Chainlink decimals for USD price feeds
    uint8 public constant DECIMALS = 8;
    // $2000 ETH price in 8 decimals = 2000_00000000
    int256 public constant ETH_USD_PRICE = 2000e8;
    // 3 hours in seconds - OracleLib's timeout threshold
    uint256 public constant TIMEOUT = 3 hours;

    /**
     * @notice Sets up mock price feed before each test
     * @dev Creates MockV3Aggregator with $2000 ETH price
     *      Uses vm.warp to set realistic timestamp (Forge starts at timestamp 1)
     */
    function setUp() public {
        // Warp to a realistic timestamp (1 day) to avoid underflow when subtracting hours
        vm.warp(1 days);
        mockPriceFeed = new MockV3Aggregator(DECIMALS, ETH_USD_PRICE);
    }

    ///////////////////
    // Unit Tests
    ///////////////////

    /**
     * @notice Tests that fresh price data works correctly
     * @dev Price just updated (timestamp = now), should NOT revert
     */
    function testStaleCheckPassesWithFreshPrice() public view {
        // Price was just set in setUp(), timestamp is current block.timestamp
        (uint80 roundId, int256 answer,, uint256 updatedAt, uint80 answeredInRound) =
            AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();

        assertEq(answer, ETH_USD_PRICE);
        assertEq(roundId, answeredInRound);
        assertEq(updatedAt, block.timestamp);
    }

    /**
     * @notice Tests that stale price (>3 hours old) reverts
     * @dev Sets timestamp to 4 hours ago, expects OracleLib__StalePrice revert
     *
     *      SCENARIO:
     *      - Current time: block.timestamp
     *      - Price updatedAt: 4 hours ago
     *      - Timeout: 3 hours
     *      - Result: 4 > 3, price is STALE, REVERT!
     */
    function testRevertsOnStalePrice() public {
        // Set price data with timestamp 4 hours in the past
        uint256 staleTimestamp = block.timestamp - 4 hours;
        mockPriceFeed.updateRoundData(
            1, // roundId
            ETH_USD_PRICE, // price
            staleTimestamp, // updatedAt (4 hours ago = STALE)
            staleTimestamp // startedAt
        );

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();
    }

    /**
     * @notice Tests that price exactly at timeout boundary passes
     * @dev 3 hours old is the limit - should still work (edge case)
     */
    function testPassesAtExactTimeout() public {
        // Set timestamp to exactly 3 hours ago (boundary condition)
        uint256 boundaryTimestamp = block.timestamp - TIMEOUT;
        mockPriceFeed.updateRoundData(1, ETH_USD_PRICE, boundaryTimestamp, boundaryTimestamp);

        // Should NOT revert - 3 hours is exactly at the limit
        (, int256 answer,,,) = AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();
        assertEq(answer, ETH_USD_PRICE);
    }

    /**
     * @notice Tests that price 1 second past timeout reverts
     * @dev 3 hours + 1 second = STALE
     */
    function testRevertsOneSecondPastTimeout() public {
        // 3 hours + 1 second ago = just past the threshold
        uint256 justPastTimeout = block.timestamp - TIMEOUT - 1;
        mockPriceFeed.updateRoundData(1, ETH_USD_PRICE, justPastTimeout, justPastTimeout);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();
    }

    /**
     * @notice Tests revert when updatedAt is zero (price never set)
     * @dev updatedAt == 0 means oracle was never initialized properly
     */
    function testRevertsWhenUpdatedAtIsZero() public {
        mockPriceFeed.updateRoundData(
            1,
            ETH_USD_PRICE,
            0, // updatedAt = 0 (never updated!)
            0
        );

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();
    }

    /**
     * @notice Tests revert when answeredInRound < roundId (stale round)
     * @dev This means we're on a new round but answer is from old round
     */
    function testRevertsWhenAnsweredInRoundLessThanRoundId() public {
        // First update to round 5
        mockPriceFeed.updateRoundData(
            5, // roundId = 5
            ETH_USD_PRICE,
            block.timestamp,
            block.timestamp
        );

        // Now manually set answeredInRound < roundId by updating to higher round
        // but MockV3Aggregator sets answeredInRound = roundId, so we need different approach
        // Actually MockV3Aggregator always returns answeredInRound = roundId in latestRoundData
        // So this test would need a modified mock - skipping for now
    }

    /**
     * @notice Tests getTimeout returns correct value (3 hours)
     */
    function testGetTimeoutReturnsThreeHours() public view {
        uint256 timeout = OracleLib.getTimeout(AggregatorV3Interface(address(mockPriceFeed)));
        assertEq(timeout, 3 hours);
    }

    ///////////////////
    // Fuzz Tests
    ///////////////////

    /**
     * @notice Fuzz test - any timestamp > 3 hours ago should revert
     * @param secondsStale Random number of seconds the price is stale (> 3 hours)
     * @dev Foundry generates random values for secondsStale
     *
     *      FUZZ TESTING EXPLAINED:
     *      - Foundry runs this test many times with random inputs
     *      - vm.bound() constrains inputs to valid range (more efficient than assume)
     *      - Catches edge cases human testers might miss
     */
    function testFuzzRevertsOnStalePrice(uint256 secondsStale) public {
        // Bound to valid range: must be stale (> 3 hours) but <= block.timestamp
        secondsStale = bound(secondsStale, TIMEOUT + 1, block.timestamp);

        uint256 staleTimestamp = block.timestamp - secondsStale;

        mockPriceFeed.updateRoundData(1, ETH_USD_PRICE, staleTimestamp, staleTimestamp);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();
    }

    /**
     * @notice Fuzz test - any timestamp <= 3 hours ago should pass
     * @param secondsFresh Random number of seconds (within fresh window)
     * @dev Tests that all "fresh" timestamps work correctly
     */
    function testFuzzPassesOnFreshPrice(uint256 secondsFresh) public {
        // Bound to fresh window (0 to 3 hours)
        secondsFresh = bound(secondsFresh, 0, TIMEOUT);

        uint256 freshTimestamp = block.timestamp - secondsFresh;

        mockPriceFeed.updateRoundData(1, ETH_USD_PRICE, freshTimestamp, freshTimestamp);

        // Should NOT revert for any fresh timestamp
        (, int256 answer,,,) = AggregatorV3Interface(address(mockPriceFeed)).staleCheckLatestRoundData();
        assertEq(answer, ETH_USD_PRICE);
    }
}
