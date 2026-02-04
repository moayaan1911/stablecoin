// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {DecentralizedStableCoin} from "./DecentralizedStableCoin.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/interfaces/AggregatorV3Interface.sol";
import {OracleLib} from "./libraries/OracleLib.sol";

/**
 * @title DSCEngine
 * @author moayaan.eth
 *
 * The system is designed to be as minimal as possible, and have the tokens maintain a 1
 * token == $1 peg. This minimalism is why each feature is narrowly scoped so the protocol
 * only handles collateral management and dollar stability.
 * @notice This stablecoin has the properties:
 * - Exogenous Collateral – backed by on-chain assets like WETH and WBTC that retain value
 *   even if the stablecoin fails, because they are not reliant on DSC for their worth.
 * - Dollar Pegged – maintains a $1 target through minting/burning rules and collateral ratios.
 * - Algorithmically Stable – price stability enforced by protocol logic without discretionary
 *   governance or fees.
 *
 * It is similar to DAI if DAI had no governance, no fees, and was only backed by WETH and
 * WBTC.
 *
 * @notice This contract is the core of the DSC System. It handles all the logic for mining and
 * redeeming DSC, as well as depositing & withdrawing collateral. It focuses on tracking each
 * user’s collateral, enforcing over-collateralization ratios, and minting/burning the stablecoin
 * to keep the peg without introducing any additional protocol-level fees.
 * @dev The contract is VERY loosely based on the MakerDAO system, but we drop governance,
 * system fees, and rely solely on WETH and WBTC as acceptable collateral. The goal is to keep
 * the rules deterministic and easy to audit so the minting/redeeming path remains transparent.
 */
contract DSCEngine is ReentrancyGuard {
    using OracleLib for AggregatorV3Interface;

    error DSCEngine__AmountMustBeMoreThanZero();
    error DSCEngine__NotZeroAddress();
    error DSCEngine__TokenNotAllowed();
    error DSCEngine__TokenAddressesAndPriceFeedAddressesLengthsMustBeTheSame();
    error DSCEngine__TransferFailed();
    error DSCEngine__HealthFactorIsBroken(uint256 healthFactor);
    error DSCEngine__MintFailed();
    error DSCEngine__HealthFactorIsNotBroken(uint256 healthFactor);
    error DSCEngine__HealthFactorNotImproved(uint256 endingHealthFactor, uint256 startingHealthFactor);

    // Chainlink returns 8 decimals, multiply by 1e10 to get 18 decimals
    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    // Standard 18 decimal precision for calculations
    uint256 private constant PRECISION = 1e18;
    // 50 = can only borrow 50% of collateral value ($1000 collateral = $500 max DSC)
    uint256 private constant LIQUIDATION_THRESHOLD = 50;
    // Used in threshold percentage math (50/100 = 50%)
    uint256 private constant LIQUIDATION_PRECISION = 100;
    // 10% bonus for liquidators (they get 110% of the debt back)
    uint256 private constant LIQUIDATION_BONUS = 10;
    // Health factor >= 1e18 (1.0) is safe, below = can be liquidated
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;

    // Token address => its Chainlink price feed address
    mapping(address tokenAddress => address priceFeedAddress) private s_priceFeeds;
    // User => Token => Amount deposited (tracks each user's collateral per token)
    mapping(address userAddress => mapping(address tokenAddress => uint256 c)) private s_collateralDeposited;
    // User => Total DSC minted (their debt to the protocol)
    mapping(address userAddress => uint256 amountOfDSCMinted) private s_DSCMinted;
    // List of allowed collateral tokens [WETH, WBTC]
    address[] private s_collateralTokens;

    // The DSC stablecoin contract this engine controls (can mint/burn)
    DecentralizedStableCoin private immutable i_dsc;

    event CollateralDeposited(address indexed user, address indexed token, uint256 indexed amount);
    event CollateralRedeemed(address indexed from, address indexed to, address indexed token, uint256 amount);

    // Modifier to ensure amount is greater than zero
    modifier moreThanZero(uint256 _amount) {
        if (_amount <= 0) {
            revert DSCEngine__AmountMustBeMoreThanZero();
        }
        _;
    }

    // Modifier to ensure address is not zero address
    modifier isZeroAddress(address _address) {
        if (_address == address(0)) {
            revert DSCEngine__NotZeroAddress();
        }
        _;
    }

    // Modifier to ensure token is allowed as collateral
    modifier isAllowedToken(address _token) {
        if (s_priceFeeds[_token] == address(0)) {
            revert DSCEngine__TokenNotAllowed();
        }
        _;
    }

    /**
     * @notice Constructor - Sets up the DSCEngine contract with initial configuration
     * @param _tokenAddresses Array of collateral token addresses (like WETH, WBTC) that users can deposit
     * @param _priceFeedAddresses Array of price feed addresses that provide USD values for each collateral token
     * @param _dscTokenAddress Address of the DSC token contract that this engine will mint/burn
     */
    constructor(address[] memory _tokenAddresses, address[] memory _priceFeedAddresses, address _dscTokenAddress) {
        // Ensure token and price feed arrays have matching lengths
        if (_tokenAddresses.length != _priceFeedAddresses.length) {
            revert DSCEngine__TokenAddressesAndPriceFeedAddressesLengthsMustBeTheSame();
        }

        // Map each collateral token to its corresponding price feed and store the token addresses
        for (uint256 i = 0; i < _tokenAddresses.length; i++) {
            s_priceFeeds[_tokenAddresses[i]] = _priceFeedAddresses[i];
            s_collateralTokens.push(_tokenAddresses[i]);
        }

        // Store the DSC token contract address (immutable after deployment)
        i_dsc = DecentralizedStableCoin(_dscTokenAddress);
    }

    /**
     * @notice Deposits collateral into the protocol
     * @dev This function allows users to deposit collateral tokens into the DSC protocol. The collateral is tracked per user per token and can be used to mint DSC.
     * @param _collateralAddress The address of the collateral token to deposit (must be an allowed token like WETH or WBTC)
     * @param _collateralAmount The amount of collateral tokens to deposit (must be greater than zero)
     * @custom:modifiers moreThanZero(_collateralAmount) - Ensures the deposited amount is greater than zero
     * @custom:modifiers isZeroAddress(_collateralAddress) - Ensures the collateral address is not the zero address
     * @custom:modifiers isAllowedToken(_collateralAddress) - Ensures the collateral token is allowed in the protocol
     * @custom:modifiers nonReentrant - Prevents reentrancy attacks
     * @custom:emits CollateralDeposited(msg.sender, _collateralAddress, _collateralAmount) - Emitted when collateral is successfully deposited
     */
    function depositCollateral(address _collateralAddress, uint256 _collateralAmount)
        public
        moreThanZero(_collateralAmount)
        isZeroAddress(_collateralAddress)
        isAllowedToken(_collateralAddress)
        nonReentrant
    {
        s_collateralDeposited[msg.sender][_collateralAddress] += _collateralAmount;
        emit CollateralDeposited(msg.sender, _collateralAddress, _collateralAmount);
        bool success = IERC20(_collateralAddress).transferFrom(msg.sender, address(this), _collateralAmount);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    /**
     * @notice Mint DSC stablecoin against your deposited collateral
     * @param _amountOfDSCToMint Amount of DSC to mint (18 decimals)
     * @dev User must have enough collateral to keep health factor >= 1.0
     *
     *      EXAMPLE:
     *      - You deposited 1 ETH worth $2000
     *      - With 50% threshold, max mintable = $1000 DSC
     *      - If you mint $500 DSC, health factor = good
     *      - If you try to mint $1500 DSC, transaction reverts
     */
    function mintDSC(uint256 _amountOfDSCToMint)
        public
        moreThanZero(_amountOfDSCToMint)
        isZeroAddress(msg.sender)
        nonReentrant
    {
        s_DSCMinted[msg.sender] += _amountOfDSCToMint;
        _revertIfHealthFactorIsBroken(msg.sender);
        bool success = i_dsc.mint(msg.sender, _amountOfDSCToMint);
        if (!success) {
            revert DSCEngine__MintFailed();
        }
    }

    /**
     * @notice Deposits collateral and mints DSC in a single transaction
     * @param _collateralAddress The address of the collateral token (WETH or WBTC)
     * @param _collateralAmount Amount of collateral to deposit
     * @param _amountOfDSCToMint Amount of DSC tokens to mint
     * @dev Convenience function that combines depositCollateral() and mintDSC()
     *      User must have approved this contract to spend their collateral first
     *
     *      EXAMPLE:
     *      - User deposits 2 WETH (worth $4000) and mints 1000 DSC
     *      - Health factor must stay above MIN_HEALTH_FACTOR after both operations
     */
    function depositCollateralAndMintDSC(
        address _collateralAddress,
        uint256 _collateralAmount,
        uint256 _amountOfDSCToMint
    )
        external
        moreThanZero(_collateralAmount)
        moreThanZero(_amountOfDSCToMint)
        isZeroAddress(_collateralAddress)
        isAllowedToken(_collateralAddress)
    {
        depositCollateral(_collateralAddress, _collateralAmount);
        mintDSC(_amountOfDSCToMint);
    }

    /**
     * @notice Withdraw your collateral from the protocol
     * @param _tokenCollateralAddress Which token to withdraw (WETH or WBTC)
     * @param _amountOfCollateral How much to withdraw
     * @dev You can only withdraw if your health factor stays >= 1.0 after withdrawal
     *
     *      EXAMPLE:
     *      - You deposited 2 ETH ($4000), minted $1000 DSC
     *      - Adjusted collateral = $4000 * 50% = $2000
     *      - Health factor = $2000 / $1000 = 2.0 (healthy)
     *
     *      - You want to withdraw 1 ETH ($2000)
     *      - New collateral = $2000, adjusted = $1000
     *      - New health factor = $1000 / $1000 = 1.0 (still safe!)
     *
     *      - If you try to withdraw 1.5 ETH ($3000)
     *      - New collateral = $1000, adjusted = $500
     *      - New health factor = $500 / $1000 = 0.5 (REVERTS! Too risky)
     */
    function redeemCollateral(address _tokenCollateralAddress, uint256 _amountOfCollateral)
        public
        moreThanZero(_amountOfCollateral)
        isZeroAddress(_tokenCollateralAddress)
        isAllowedToken(_tokenCollateralAddress)
        nonReentrant
    {
        _redeemCollateral(msg.sender, msg.sender, _tokenCollateralAddress, _amountOfCollateral);
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    /**
     * @notice Burn your DSC to reduce your debt (and improve health factor)
     * @param _amountOfDSCToBurn How much DSC to burn
     * @dev Burns DSC = reduces your debt = increases your health factor
     *
     *      WHY BURN DSC?
     *      - Your debt goes down, collateral stays same = safer position
     *      - Lets you withdraw more collateral later
     *
     *      EXAMPLE:
     *      - You have $2000 collateral, $800 DSC debt
     *      - Adjusted collateral = $2000 * 50% = $1000
     *      - Health factor = $1000 / $800 = 1.25
     *
     *      - You burn $300 DSC
     *      - New debt = $500 DSC
     *      - New health factor = $1000 / $500 = 2.0 (much safer!)
     *
     *      Think of it like paying back a loan - less debt = more freedom
     */
    function burnDSC(uint256 _amountOfDSCToBurn) public moreThanZero(_amountOfDSCToBurn) {
        _burnDSC(_amountOfDSCToBurn, msg.sender, msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    /**
     * @notice Burn DSC AND withdraw collateral in one transaction
     * @param _tokenCollateralAddress Which collateral to withdraw (WETH or WBTC)
     * @param _amountOfCollateral How much collateral to withdraw
     * @param _amountOfDSC How much DSC to burn
     * @dev Convenience function - combines burnDSC() + redeemCollateral()
     *      Burns DSC first (reduces debt), then withdraws collateral
     *
     *      EXAMPLE - Closing your position:
     *      - You have 1 ETH ($2000) collateral, $500 DSC debt
     *      - You want to exit completely
     *
     *      Step 1: Burn $500 DSC (debt becomes $0)
     *      Step 2: Withdraw 1 ETH (collateral becomes $0)
     *
     *      Result: Position fully closed, you got your ETH back!
     */
    function redeemCollateralForDSC(address _tokenCollateralAddress, uint256 _amountOfCollateral, uint256 _amountOfDSC)
        public
        moreThanZero(_amountOfCollateral)
        moreThanZero(_amountOfDSC)
        isZeroAddress(_tokenCollateralAddress)
        isAllowedToken(_tokenCollateralAddress)
    {
        burnDSC(_amountOfDSC);
        redeemCollateral(_tokenCollateralAddress, _amountOfCollateral);
    }

    /**
     * @notice Liquidate an unhealthy user's position and earn a 10% bonus
     * @param _tokenCollateralAddress Which collateral to take (WETH or WBTC)
     * @param _userAddressWhoseHealthFactorIsBroken The user being liquidated
     * @param _amountOfDSCToBurnToClaimLiquidation How much of their debt you'll pay off
     * @dev Anyone can liquidate users with health factor < 1.0
     *
     *      ============================================
     *      WHY LIQUIDATION EXISTS (Simple Explanation)
     *      ============================================
     *      Protocol needs to stay overcollateralized to keep DSC = $1
     *      If someone's collateral drops too low, they become a risk
     *      Liquidators "clean up" risky positions and get rewarded for it
     *
     *      ============================================
     *      STEP-BY-STEP EXAMPLE
     *      ============================================
     *
     *      SETUP - Bob's Position:
     *      - Bob deposited 1 ETH when ETH = $2000
     *      - Bob minted $1000 DSC (his debt)
     *      - Adjusted collateral = $2000 * 50% = $1000
     *      - Health factor = $1000 / $1000 = 1.0 (barely safe)
     *
     *      PRICE CRASH - ETH drops to $1500:
     *      - Bob's collateral now worth $1500
     *      - Adjusted collateral = $1500 * 50% = $750
     *      - Health factor = $750 / $1000 = 0.75 (UNHEALTHY!)
     *      - Bob can now be liquidated!
     *
     *      LIQUIDATION - Alice liquidates Bob:
     *      - Alice decides to pay off $500 of Bob's debt
     *      - She needs to spend $500 DSC from her wallet
     *
     *      MATH - How much ETH does Alice get?
     *      Step 1: Convert $500 to ETH amount
     *              $500 / $1500 per ETH = 0.333 ETH
     *
     *      Step 2: Add 10% bonus
     *              Bonus = 0.333 * 10% = 0.0333 ETH
     *              Total = 0.333 + 0.0333 = 0.3666 ETH
     *
     *      RESULT:
     *      - Alice spent: $500 DSC
     *      - Alice received: 0.3666 ETH (worth $550 at $1500/ETH)
     *      - Alice profit: $50 (the 10% bonus!)
     *
     *      - Bob's new debt: $1000 - $500 = $500 DSC
     *      - Bob's new collateral: 1 - 0.3666 = 0.6334 ETH ($950)
     *      - Bob's new adjusted: $950 * 50% = $475
     *      - Bob's new health factor: $475 / $500 = 0.95
     *
     *      ============================================
     *      WHY LIQUIDATORS PROFIT
     *      ============================================
     *      - They pay $500 worth of debt
     *      - They get $550 worth of collateral (10% more)
     *      - This incentivizes people to liquidate bad positions
     *      - Keeps the whole protocol healthy!
     *
     *      ============================================
     *      IMPORTANT CHECKS
     *      ============================================
     *      1. Target user must have health factor < 1.0
     *      2. Liquidation must IMPROVE target's health factor
     *      3. Liquidator's own health factor must stay >= 1.0
     */
    function liquidate(
        address _tokenCollateralAddress,
        address _userAddressWhoseHealthFactorIsBroken,
        uint256 _amountOfDSCToBurnToClaimLiquidation
    )
        public
        moreThanZero(_amountOfDSCToBurnToClaimLiquidation)
        isZeroAddress(_tokenCollateralAddress)
        isAllowedToken(_tokenCollateralAddress)
        nonReentrant
    {
        // Check: Can only liquidate unhealthy positions (health factor < 1.0)
        uint256 startingUserHealthFactor = _healthFactor(_userAddressWhoseHealthFactorIsBroken);
        if (startingUserHealthFactor >= MIN_HEALTH_FACTOR) {
            revert DSCEngine__HealthFactorIsNotBroken(startingUserHealthFactor);
        }
        // Convert the DSC amount to equivalent collateral tokens
        // Example: $500 DSC at ETH price $1500 = 0.333 ETH
        uint256 tokenCollateralAmountFromUSD =
            getTokenAmountFromUsd(_tokenCollateralAddress, _amountOfDSCToBurnToClaimLiquidation);

        // Calculate 10% bonus for liquidator
        // Example: 0.333 ETH * 10% = 0.0333 ETH bonus
        uint256 bonus = (tokenCollateralAmountFromUSD * LIQUIDATION_BONUS) / LIQUIDATION_PRECISION;

        // Total collateral liquidator receives = base + bonus
        // Example: 0.333 + 0.0333 = 0.3666 ETH
        uint256 totalAmountToRedeem = tokenCollateralAmountFromUSD + bonus;

        // Transfer collateral from bad user to liquidator
        _redeemCollateral(
            _userAddressWhoseHealthFactorIsBroken, msg.sender, _tokenCollateralAddress, totalAmountToRedeem
        );
        // Burn DSC from liquidator's wallet, reduce bad user's debt
        _burnDSC(_amountOfDSCToBurnToClaimLiquidation, _userAddressWhoseHealthFactorIsBroken, msg.sender);

        // Verify: Liquidation must improve the bad user's health factor
        uint256 endingUserHealthFactor = _healthFactor(_userAddressWhoseHealthFactorIsBroken);
        if (endingUserHealthFactor <= startingUserHealthFactor) {
            revert DSCEngine__HealthFactorNotImproved(endingUserHealthFactor, startingUserHealthFactor);
        }

        // Verify: Liquidator's own position must stay healthy
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    /**
     * @notice Converts a USD amount to equivalent token amount
     * @param _token Which token (WETH or WBTC)
     * @param _amount USD amount (18 decimals)
     * @return Token amount (18 decimals)
     * @dev This is the REVERSE of getUSDValue()
     *      getUSDValue: tokens -> USD
     *      getTokenAmountFromUsd: USD -> tokens
     *
     *      MATH EXAMPLE (Simple):
     *      - You want to know: How much ETH is $500 worth?
     *      - ETH price = $1500
     *      - Answer: $500 / $1500 = 0.333 ETH
     *
     *      MATH EXAMPLE (With Decimals):
     *      - _amount = 500e18 ($500 in 18 decimals)
     *      - price from Chainlink = 1500_00000000 (8 decimals)
     *      - price * 1e10 = 1500e18 (convert to 18 decimals)
     *
     *      Formula: (amount * PRECISION) / (price * ADDITIONAL_FEED_PRECISION)
     *             = (500e18 * 1e18) / (1500_00000000 * 1e10)
     *             = 500e36 / 1500e18
     *             = 0.333e18 (0.333 ETH in 18 decimals)
     */
    function getTokenAmountFromUsd(address _token, uint256 _amount) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[_token]);
        (, int256 price,,,) = priceFeed.staleCheckLatestRoundData();
        return (_amount * PRECISION) / (uint256(price) * ADDITIONAL_FEED_PRECISION);
    }

    /**
     * @notice Get total USD value of all collateral a user has deposited
     * @param _user The user's address to check
     * @return collateralValueInUSD Total collateral value in USD (18 decimals)
     * @dev Loops through WETH and WBTC, sums up their USD values
     *
     *      EXAMPLE:
     *      - User has 1 WETH (worth $2000) + 0.5 WBTC (worth $15000)
     *      - Returns: $2000 + $15000 = $17000 (as 17000e18)
     */
    function getAccountCollateralValue(address _user) public view returns (uint256 collateralValueInUSD) {
        for (uint256 i = 0; i < s_collateralTokens.length; i++) {
            address tokenAddress = s_collateralTokens[i];
            uint256 amoutOfTokenDeposited = s_collateralDeposited[_user][tokenAddress];
            collateralValueInUSD += getUSDValue(tokenAddress, amoutOfTokenDeposited);
        }
    }

    /**
     * @notice Converts token amount to USD value using Chainlink price feed
     * @param _token Token address (WETH or WBTC)
     * @param _amount Amount of tokens (18 decimals)
     * @return collateralValueInUSD USD value (18 decimals)
     * @dev Chainlink gives 8 decimals, we convert to 18 decimals
     *
     *      MATH EXAMPLE:
     *      - You have 1 ETH, price is $2000
     *      - Chainlink returns: 2000_00000000 (2000 with 8 decimals)
     *      - We multiply by 1e10: 2000_000000000000000000 (2000 with 18 decimals)
     *      - Multiply by amount (1e18): 2000e18 * 1e18 = 2000e36
     *      - Divide by PRECISION (1e18): 2000e36 / 1e18 = 2000e18
     *      - Result: $2000 in 18 decimal format
     */
    function getUSDValue(address _token, uint256 _amount) public view returns (uint256 collateralValueInUSD) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[_token]);
        (, int256 price,,,) = priceFeed.staleCheckLatestRoundData();
        return ((uint256(price) * ADDITIONAL_FEED_PRECISION) * _amount) / PRECISION;
    }

    /**
     * @notice Get a user's complete position info - their debt and collateral value
     * @param _user The address to check
     * @return totalDSCMinted How much DSC the user has minted (their debt)
     * @return collateralValueInUSD Total USD value of their deposited collateral
     * @dev Public wrapper for private _getAccountInformation()
     *
     *      EXAMPLE:
     *      - User deposited 2 ETH ($4000) and minted $1000 DSC
     *      - Returns: (1000e18, 4000e18)
     *
     *      Used by frontend/bots to check if a user can be liquidated:
     *      - If collateralValueInUSD * 50% < totalDSCMinted → LIQUIDATABLE!
     */
    function getAccountInformation(address _user)
        external
        view
        returns (uint256 totalDSCMinted, uint256 collateralValueInUSD)
    {
        (totalDSCMinted, collateralValueInUSD) = _getAccountInformation(_user);
    }

    /**
     * @notice Get how much of a specific collateral token a user has deposited
     * @param _user The user's address
     * @param _token The collateral token address (WETH or WBTC)
     * @return The amount of tokens deposited
     */
    function getCollateralBalanceOfUser(address _user, address _token) external view returns (uint256) {
        return s_collateralDeposited[_user][_token];
    }

    /**
     * @notice Get a user's health factor
     * @param _user The user's address
     * @return Health factor (>= 1e18 is safe, < 1e18 is liquidatable)
     */
    function getHealthFactor(address _user) external view returns (uint256) {
        return _healthFactor(_user);
    }

    /**
     * @notice Get the list of all allowed collateral tokens
     * @return Array of collateral token addresses [WETH, WBTC]
     */
    function getCollateralTokens() external view returns (address[] memory) {
        return s_collateralTokens;
    }

    /**
     * @notice Get the DSC token contract address
     * @return Address of the DecentralizedStableCoin contract
     */
    function getDscAddress() external view returns (address) {
        return address(i_dsc);
    }

    /**
     * @notice Get the price feed address for a specific collateral token
     * @param _token The collateral token address
     * @return The Chainlink price feed address for that token
     */
    function getPriceFeedAddress(address _token) external view returns (address) {
        return s_priceFeeds[_token];
    }

    /**
     * @notice Get the liquidation threshold (50 = 50% collateralization)
     * @return The liquidation threshold constant
     */
    function getLiquidationThreshold() external pure returns (uint256) {
        return LIQUIDATION_THRESHOLD;
    }

    /**
     * @notice Get the liquidation bonus percentage (10 = 10% bonus)
     * @return The liquidation bonus constant
     */
    function getLiquidationBonus() external pure returns (uint256) {
        return LIQUIDATION_BONUS;
    }

    /**
     * @notice Get the minimum health factor required (1e18 = 1.0)
     * @return The minimum health factor constant
     */
    function getMinHealthFactor() external pure returns (uint256) {
        return MIN_HEALTH_FACTOR;
    }

    /**
     * @notice Get the precision used in calculations (1e18)
     * @return The precision constant
     */
    function getPrecision() external pure returns (uint256) {
        return PRECISION;
    }

    /**
     * @notice Get the additional feed precision multiplier (1e10)
     * @return The additional feed precision constant
     */
    function getAdditionalFeedPrecision() external pure returns (uint256) {
        return ADDITIONAL_FEED_PRECISION;
    }

    /**
     * @notice Get the liquidation precision (100 for percentage calculations)
     * @return The liquidation precision constant
     */
    function getLiquidationPrecision() external pure returns (uint256) {
        return LIQUIDATION_PRECISION;
    }

    /**
     * @notice Checks if user's health factor is safe, reverts if not
     * @param _user The user to check
     * @dev Called after minting to make sure user isn't undercollateralized
     */
    function _revertIfHealthFactorIsBroken(address _user) internal view {
        uint256 userHealthFactor = _healthFactor(_user);
        if (userHealthFactor < MIN_HEALTH_FACTOR) {
            revert DSCEngine__HealthFactorIsBroken(userHealthFactor);
        }
    }

    /**
     * @notice Calculates how "healthy" a user's position is
     * @param _user The user to check
     * @return healthFactor The health factor (>= 1e18 is safe, < 1e18 is liquidatable)
     * @dev Formula: (adjustedCollateral * precision) / debt
     *
     *      HEALTHY EXAMPLE:
     *      - User deposited $1000 ETH, minted $200 DSC
     *      - Adjusted collateral = $1000 * 50% = $500
     *      - Health factor = ($500 * 1e18) / $200 = 2.5e18
     *      - 2.5 > 1.0 = HEALTHY (safe, can't be liquidated)
     *
     *      UNHEALTHY EXAMPLE:
     *      - User deposited $1000 ETH, minted $600 DSC
     *      - Adjusted collateral = $1000 * 50% = $500
     *      - Health factor = ($500 * 1e18) / $600 = 0.83e18
     *      - 0.83 < 1.0 = UNHEALTHY (can be liquidated!)
     *
     *      TLDR: Higher health factor = safer position
     */
    function _healthFactor(address _user) private view returns (uint256 healthFactor) {
        (uint256 totalDSCMinted, uint256 collateralValueInUSD) = _getAccountInformation(_user);
        // If user has no debt, they're infinitely healthy
        if (totalDSCMinted == 0) return type(uint256).max;
        uint256 collateralAdjustedForThreshold = (collateralValueInUSD * LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        // Formula: (adjustedCollateral * precision) / debt
        // Higher collateral, lower debt = higher health factor = GOOD
        return (collateralAdjustedForThreshold * PRECISION) / totalDSCMinted;
    }

    /**
     * @notice Gets user's debt and collateral info in one call
     * @param _user The user to check
     * @return totalDSCMinted How much DSC the user owes (their debt)
     * @return collateralValueInUSD Total USD value of their deposited collateral
     */
    function _getAccountInformation(address _user)
        private
        view
        returns (uint256 totalDSCMinted, uint256 collateralValueInUSD)
    {
        totalDSCMinted = s_DSCMinted[_user];
        collateralValueInUSD = getAccountCollateralValue(_user);
    }

    /**
     * @notice Internal function to transfer collateral from one address to another
     * @param _from Address losing the collateral (their balance decreases)
     * @param _to Address receiving the collateral (gets the tokens)
     * @param _tokenCollateralAddress Which token (WETH or WBTC)
     * @param _amountOfCollateral How much to transfer
     * @dev Used by both redeemCollateral() and liquidate()
     *
     *      NORMAL REDEEM: _from = user, _to = user (withdrawing own collateral)
     *      LIQUIDATION:   _from = bad user, _to = liquidator (taking their collateral)
     */
    function _redeemCollateral(address _from, address _to, address _tokenCollateralAddress, uint256 _amountOfCollateral)
        private
    {
        s_collateralDeposited[_from][_tokenCollateralAddress] -= _amountOfCollateral;
        emit CollateralRedeemed(_from, _to, _tokenCollateralAddress, _amountOfCollateral);
        bool success = IERC20(_tokenCollateralAddress).transfer(_to, _amountOfCollateral);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    /**
     * @notice Internal function to burn DSC and reduce someone's debt
     * @param _amountOfDSCToBurn How much DSC to burn
     * @param _onBehalfOf Whose debt gets reduced (their s_DSCMinted goes down)
     * @param _from Who is paying the DSC (whose wallet DSC comes from)
     * @dev Used by both burnDSC() and liquidate()
     *
     *      NORMAL BURN: _onBehalfOf = user, _from = user
     *                   (user paying their own debt with their own DSC)
     *
     *      LIQUIDATION: _onBehalfOf = bad user, _from = liquidator
     *                   (liquidator pays DSC, bad user's debt decreases)
     *
     *      EXAMPLE - Liquidation:
     *      - Bad user has $1000 debt
     *      - Liquidator burns $500 DSC from their wallet
     *      - Bad user's debt becomes $500 (they didn't pay, liquidator did!)
     *      - In return, liquidator got bad user's collateral + 10% bonus
     */
    function _burnDSC(uint256 _amountOfDSCToBurn, address _onBehalfOf, address _from) private {
        s_DSCMinted[_onBehalfOf] -= _amountOfDSCToBurn;
        bool success = IERC20(address(i_dsc)).transferFrom(_from, address(this), _amountOfDSCToBurn);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
        i_dsc.burn(_amountOfDSCToBurn);
    }
}
