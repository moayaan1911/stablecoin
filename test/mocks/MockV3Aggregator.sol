// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/**
 * @title MockV3Aggregator
 * @notice Fake Chainlink price feed for local testing on Anvil
 * @dev Real Chainlink price feeds (like ETH/USD) only exist on mainnet and testnets.
 *      When you run tests locally with `forge test`, there's no Chainlink infrastructure.
 *      This mock contract pretends to be a Chainlink feed so your DSCEngine can still
 *      call `latestRoundData()` and get a price back.
 *
 *      In tests, you can call `updateAnswer()` to simulate price crashes/pumps
 *      and test how your protocol handles those scenarios (like liquidations).
 *
 *      Implements the same function signatures as Chainlink's AggregatorV3Interface.
 */
contract MockV3Aggregator {
    // Version of the aggregator (always 0 for this mock)
    uint256 public constant version = 0;

    // Number of decimals the price has. Chainlink USD feeds use 8 decimals.
    // So $2000.00 is stored as 2000_00000000 (2000e8)
    uint8 public decimals;

    // The current price. This is what DSCEngine reads to value collateral.
    // Stored as int256 because prices can technically be negative (rare edge cases)
    int256 public latestAnswer;

    // Block timestamp when the price was last updated
    uint256 public latestTimestamp;

    // Counter that increments each time price updates. Used to track price history.
    uint256 public latestRound;

    // Maps round ID => price at that round (for historical lookups)
    mapping(uint256 => int256) public getAnswer;

    // Maps round ID => timestamp when that round's price was set
    mapping(uint256 => uint256) public getTimestamp;

    // Maps round ID => when that round started (internal use)
    mapping(uint256 => uint256) private getStartedAt;

    /**
     * @notice Creates a new mock price feed with starting values
     * @param _decimals How many decimals the price uses. Use 8 for USD feeds.
     *                  This matches real Chainlink behavior where ETH/USD has 8 decimals.
     * @param _initialAnswer The starting price. For ETH at $2000, pass 2000e8 (200000000000).
     *                       For BTC at $40000, pass 40000e8 (4000000000000).
     * @dev Called once when deploying. Sets decimals and records the first price.
     */
    constructor(uint8 _decimals, int256 _initialAnswer) {
        decimals = _decimals;
        updateAnswer(_initialAnswer);
    }

    /**
     * @notice Updates the price - THIS IS YOUR MAIN TESTING TOOL
     * @param _answer The new price to set
     * @dev Use this in tests to simulate market conditions:
     *      - mockEthFeed.updateAnswer(1000e8) => ETH crashes to $1000
     *      - mockEthFeed.updateAnswer(3000e8) => ETH pumps to $3000
     *
     *      This lets you test liquidations, health factors, and edge cases
     *      without needing real market movements.
     */
    function updateAnswer(int256 _answer) public {
        latestAnswer = _answer;
        latestTimestamp = block.timestamp;
        latestRound++;
        getAnswer[latestRound] = _answer;
        getTimestamp[latestRound] = block.timestamp;
        getStartedAt[latestRound] = block.timestamp;
    }

    /**
     * @notice Manually override all round data at once
     * @param _roundId The round ID to set
     * @param _answer Price for this round
     * @param _timestamp When this price was recorded
     * @param _startedAt When this round began
     * @dev Advanced usage only. Most tests just need updateAnswer().
     *      Use this if you need to test specific round ID scenarios
     *      or manipulate timestamps for time-based tests.
     */
    function updateRoundData(uint80 _roundId, int256 _answer, uint256 _timestamp, uint256 _startedAt) public {
        latestRound = _roundId;
        latestAnswer = _answer;
        latestTimestamp = _timestamp;
        getAnswer[latestRound] = _answer;
        getTimestamp[latestRound] = _timestamp;
        getStartedAt[latestRound] = _startedAt;
    }

    /**
     * @notice Fetches historical price data for a specific round
     * @param _roundId The round number to look up
     * @return roundId The round ID you requested
     * @return answer The price at that round
     * @return startedAt When that round started
     * @return updatedAt When the price was updated
     * @return answeredInRound The round ID when answer was computed
     * @dev Matches Chainlink's AggregatorV3Interface so contracts work with both.
     */
    function getRoundData(uint80 _roundId)
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (_roundId, getAnswer[_roundId], getStartedAt[_roundId], getTimestamp[_roundId], _roundId);
    }

    /**
     * @notice Returns the most recent price - THIS IS WHAT DSCEngine CALLS
     * @return roundId Current round number
     * @return answer THE PRICE (e.g., 2000e8 means $2000) - most important return value
     * @return startedAt When current round started
     * @return updatedAt When price was last updated
     * @return answeredInRound Round when this answer was first computed
     * @dev Your DSCEngine.getUSDValue() calls this function to convert collateral amounts
     *      to USD values. The `answer` field is the price it uses for calculations.
     */
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (
            uint80(latestRound),
            getAnswer[latestRound],
            getStartedAt[latestRound],
            getTimestamp[latestRound],
            uint80(latestRound)
        );
    }

    /**
     * @notice Returns a string describing this price feed
     * @return A description identifying this as a mock aggregator
     * @dev Just for identification. Not used in price calculations.
     */
    function description() external pure returns (string memory) {
        return "v0.6/tests/MockV3Aggregator.sol";
    }
}
