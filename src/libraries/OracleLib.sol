// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/interfaces/AggregatorV3Interface.sol";

/**
 * @title OracleLib
 * @author Patrick Collins
 * @notice Library to check Chainlink Oracle for stale price data.
 *
 * ============================================
 * WHY DO WE NEED THIS? (The Problem)
 * ============================================
 * Chainlink oracles update prices periodically. But what if:
 * - Chainlink nodes go down?
 * - Network congestion delays updates?
 * - Oracle gets hacked/manipulated?
 *
 * If we use OLD prices, bad things happen:
 *
 * EXAMPLE - Stale Price Attack:
 * - Real ETH price: $1000 (crashed from $2000)
 * - Stale oracle price: $2000 (hasn't updated!)
 * - Attacker deposits 1 ETH
 * - Protocol thinks: 1 ETH = $2000 collateral
 * - Attacker mints: $1000 DSC (50% of $2000)
 * - Real value: Attacker got $1000 DSC for $1000 collateral
 * - Protocol is now UNDERCOLLATERALIZED!
 *
 * ============================================
 * THE SOLUTION
 * ============================================
 * If price data is stale (>3 hours old), FREEZE the protocol.
 * Better to stop all operations than use bad data.
 *
 * "So if Chainlink explodes and you have money locked... too bad."
 * This is a DESIGN CHOICE - safety over availability.
 */
library OracleLib {
    error OracleLib__StalePrice();

    // 3 hours = 10800 seconds - if price hasn't updated in 3 hours, it's stale
    uint256 private constant TIMEOUT = 3 hours;

    /**
     * @notice Fetches price data from Chainlink with staleness check
     * @param chainlinkFeed The Chainlink price feed contract
     * @return roundId, answer, startedAt, updatedAt, answeredInRound
     * @dev Reverts if price is stale - this is intentional!
     *
     * ============================================
     * HOW STALENESS CHECK WORKS
     * ============================================
     *
     * Chainlink returns these values:
     * - roundId: Current round number (e.g., 100)
     * - answer: The price (e.g., 2000_00000000 for $2000)
     * - startedAt: When this round started
     * - updatedAt: When price was last updated (IMPORTANT!)
     * - answeredInRound: Which round provided this answer
     *
     * ============================================
     * STALENESS CONDITIONS (Any = REVERT)
     * ============================================
     *
     * 1. updatedAt == 0
     *    → Price was never set (broken oracle)
     *
     * 2. answeredInRound < roundId
     *    → We're on round 100, but answer is from round 95
     *    → Oracle is behind, data is stale
     *
     * 3. block.timestamp - updatedAt > 3 hours
     *    → Price hasn't been updated in 3+ hours
     *
     * ============================================
     * EXAMPLE - Fresh Price (ALLOWED)
     * ============================================
     * - Current time: 1000000 (Unix timestamp)
     * - roundId: 100
     * - answeredInRound: 100 (same round - good!)
     * - updatedAt: 999000 (1000 seconds ago)
     * - secondsSince = 1000000 - 999000 = 1000 seconds
     * - 1000 < 10800 (3 hours) ✅ FRESH!
     *
     * ============================================
     * EXAMPLE - Stale Price (REVERTS)
     * ============================================
     * - Current time: 1000000
     * - roundId: 100
     * - answeredInRound: 100
     * - updatedAt: 985000 (15000 seconds ago = 4.16 hours)
     * - secondsSince = 1000000 - 985000 = 15000 seconds
     * - 15000 > 10800 (3 hours) ❌ STALE! REVERT!
     */
    function staleCheckLatestRoundData(AggregatorV3Interface chainlinkFeed)
        public
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound) =
            chainlinkFeed.latestRoundData();

        // Check 1 & 2: updatedAt must exist, and answer must be from current round
        if (updatedAt == 0 || answeredInRound < roundId) {
            revert OracleLib__StalePrice();
        }

        // Check 3: Price must have been updated within TIMEOUT period
        uint256 secondsSince = block.timestamp - updatedAt;
        if (secondsSince > TIMEOUT) revert OracleLib__StalePrice();

        return (roundId, answer, startedAt, updatedAt, answeredInRound);
    }

    /**
     * @notice Returns the staleness timeout threshold
     * @return TIMEOUT in seconds (10800 = 3 hours)
     * @dev Parameter is unused but kept for interface compatibility
     */
    function getTimeout(
        AggregatorV3Interface /* chainlinkFeed */
    )
        public
        pure
        returns (uint256)
    {
        return TIMEOUT;
    }
}
