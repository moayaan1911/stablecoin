// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Test, console} from "forge-std/Test.sol";
import {DeployDSCEngine} from "script/DeployDSCEngine.s.sol";
import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
import {DSCEngine} from "src/DSCEngine.sol";
import {HelperConfig} from "script/HelperConfig.s.sol";
import {ERC20Mock} from "test/mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "test/mocks/MockV3Aggregator.sol";
import {OracleLib} from "src/libraries/OracleLib.sol";

/**
 * @title DSCEngineTest
 * @author moayaan.eth
 * @notice Unit tests for the DSCEngine contract
 * @dev Uses Foundry's Test framework with cheatcodes (vm) for testing
 *
 * TEST SETUP FLOW:
 * 1. Deploy entire system using DeployDSCEngine script
 * 2. Extract deployed contracts and config
 * 3. Mint mock WETH to test user for collateral tests
 */
contract DSCEngineTest is Test {
    // Deployment script instance to deploy full system
    DeployDSCEngine deployer;
    // Main engine contract that handles collateral and minting
    DSCEngine dsce;
    // The stablecoin token contract (ERC20)
    DecentralizedStableCoin dsc;
    // Network config containing price feeds and token addresses
    HelperConfig helperConfig;
    // Chainlink price feed address for WETH/USD
    address wethUsdPriceFeed;
    // Wrapped ETH token address (used as collateral)
    address weth;
    // Test user address created via Foundry's makeAddr cheatcode
    address public USER = makeAddr("USER");
    // Liquidator address for liquidation tests
    address public LIQUIDATOR = makeAddr("LIQUIDATOR");
    // Standard collateral amount for tests (10 ETH in wei)
    uint256 public constant AMOUNT_COLLATERAL = 10 ether;
    // Initial WETH balance minted to USER for testing
    uint256 public constant STARTING_ERC20_BALANCE = 10 ether;

    // Events from DSCEngine (needed for vm.expectEmit)
    event CollateralDeposited(address indexed user, address indexed token, uint256 indexed amount);
    event CollateralRedeemed(address indexed from, address indexed to, address indexed token, uint256 amount);

    /**
     * @notice Initializes test environment before each test
     * @dev Deploys full system and gives USER 10 WETH for testing
     *
     * SETUP STEPS:
     * 1. deployer.run() → deploys DSC token, DSCEngine, and HelperConfig
     * 2. Extract wethUsdPriceFeed and weth addresses from config
     * 3. Mint 10 WETH to USER so they can deposit collateral in tests
     */
    function setUp() public {
        deployer = new DeployDSCEngine();
        (dsc, dsce, helperConfig) = deployer.run();
        (wethUsdPriceFeed,, weth,,) = helperConfig.activeNetworkConfig();
        ERC20Mock(weth).mint(USER, STARTING_ERC20_BALANCE);
    }

    /**
     * @notice Tests USD value calculation for ETH collateral
     * @dev Verifies getUSDValue returns correct price based on mock price feed
     *
     * MATH EXAMPLE (assuming ETH = $2000):
     * - amount = 15e18 (15 ETH in wei)
     * - expectedUSD = 15 ETH × $2000 = $30,000 = 30000e18 (in wei precision)
     *
     * The mock price feed returns $2000/ETH, so:
     * 15 × 2000 = 30,000 USD ✓
     */
    function testGetUSDValue() public view {
        uint256 amount = 15e18;
        uint256 expectedUSD = 30000e18;
        uint256 actualUSD = dsce.getUSDValue(weth, amount);
        assertEq(actualUSD, expectedUSD);
    }

    /**
     * @notice Tests that depositing zero collateral reverts
     * @dev Uses vm.expectRevert with error SELECTOR to check specific error
     *
     * WHAT IS .selector?
     * -----------------
     * Every error/function has a unique 4-byte identifier called "selector"
     * It's calculated as: first 4 bytes of keccak256(signature)
     *
     * SIMPLE MATH ANALOGY:
     * Think of it like a fingerprint or hash:
     * - Error: "DSCEngine__AmountMustBeMoreThanZero()"
     * - Selector: keccak256("DSCEngine__AmountMustBeMoreThanZero()")[0:4]
     * - Result: something like 0x8f4a234b (unique 4 bytes)
     *
     * WHY USE .selector?
     * - vm.expectRevert() needs to know WHICH error to expect
     * - Using .selector is cleaner than hardcoding bytes
     * - DSCEngine.DSCEngine__AmountMustBeMoreThanZero.selector
     *   ↑ Contract    ↑ Error name                      ↑ Get its 4-byte ID
     *
     * TEST FLOW:
     * 1. vm.startPrank(USER) → All following calls are "from USER"
     * 2. Approve DSCEngine to spend USER's WETH
     * 3. vm.expectRevert(...) → "The NEXT call should revert with this error"
     * 4. depositCollateral(weth, 0) → This should fail (amount = 0)
     * 5. vm.stopPrank() → Stop pretending to be USER
     */
    function testRevertIfCollateralZero() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        vm.expectRevert(DSCEngine.DSCEngine__AmountMustBeMoreThanZero.selector);
        dsce.depositCollateral(weth, 0);
        vm.stopPrank();
    }

    /**
     * @notice Tests that depositing an unauthorized token reverts
     * @dev Only WETH and WBTC are allowed as collateral in our system
     *
     *      WHY THIS MATTERS:
     *      - We can't accept random shitcoins as collateral
     *      - Only tokens with Chainlink price feeds are allowed
     *      - If no price feed exists, we can't calculate USD value!
     *
     *      TEST SETUP:
     *      - Create a random ERC20 token (not in allowed list)
     *      - Try to deposit it as collateral
     *      - Should revert with DSCEngine__TokenNotAllowed
     */
    function testRevertIfUnauthorizedToken() public {
        ERC20Mock unauthorizedToken = new ERC20Mock("Unauthorized", "UNAUTH", USER, STARTING_ERC20_BALANCE);
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__TokenNotAllowed.selector);
        dsce.depositCollateral(address(unauthorizedToken), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    /**
     * @notice Tests that depositing with zero address reverts
     * @dev Passing address(0) as collateral token should fail
     *
     *      WHY THIS MATTERS:
     *      - address(0) is not a valid token contract
     *      - Prevents accidental misconfiguration
     *      - Basic input validation for security
     *
     *      TEST: Try to deposit with address(0) as token → should revert
     */
    function testRevertIfZeroAddress() public {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__NotZeroAddress.selector);
        dsce.depositCollateral(address(0), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    /**
     * @notice Tests that constructor reverts when token and price feed arrays have different lengths
     * @dev Each collateral token needs exactly one price feed, so arrays must match
     *
     *      WHY THIS MATTERS:
     *      - tokenAddresses[0] = WETH needs priceFeedAddresses[0] = ETH/USD feed
     *      - tokenAddresses[1] = WBTC needs priceFeedAddresses[1] = BTC/USD feed
     *      - If lengths don't match, mapping would be broken!
     *
     *      TEST SETUP:
     *      - tokenAddresses has 1 element
     *      - priceFeedAddresses has 2 elements
     *      - Constructor should revert with DSCEngine__TokenAddressesAndPriceFeedAddressesLengthsMustBeTheSame
     */
    function testRevertIfTokenLengthAndPriceFeedLengthMismatch() public {
        address[] memory tokenAddresses = new address[](1);
        address[] memory priceFeedAddresses = new address[](2);
        vm.expectRevert(DSCEngine.DSCEngine__TokenAddressesAndPriceFeedAddressesLengthsMustBeTheSame.selector);
        new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));
    }

    /**
     * @notice Tests conversion from USD amount to token amount
     * @dev This is the REVERSE of getUSDValue()
     *      - getUSDValue: tokens → USD (multiply by price)
     *      - getTokenAmountFromUsd: USD → tokens (divide by price)
     *
     *      MATH (Mock ETH price = $2000):
     *      - Input: $30,000 USD
     *      - Calculation: $30,000 ÷ $2000 per ETH = 15 ETH
     *      - Expected output: 15e18 (15 ETH in wei)
     *
     *      Used in liquidation to calculate how much collateral to seize
     *      for a given USD debt amount.
     */
    function testGetTokenAmountFromUSD() public view {
        uint256 usdAmount = 30000e18;
        uint256 expectedTokenAmount = 15e18;
        uint256 actualTokenAmount = dsce.getTokenAmountFromUsd(weth, usdAmount);
        assertEq(actualTokenAmount, expectedTokenAmount);
    }

    /**
     * @notice Modifier that deposits collateral before running a test
     * @dev Reusable setup for tests that need USER to have collateral deposited
     *
     *      WHAT IT DOES:
     *      1. vm.startPrank(USER) → Pretend to be USER for following calls
     *      2. Approve DSCEngine to spend USER's WETH
     *      3. Deposit 10 WETH as collateral
     *      4. vm.stopPrank() → Stop pretending
     *      5. _; → Run the actual test function
     */
    modifier DepositCollateral() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
        _;
    }

    /**
     * @notice Tests that depositing collateral correctly updates account info
     * @dev Verifies getAccountInformation returns correct values after deposit
     *
     *      TEST FLOW:
     *      1. DepositCollateral modifier runs → USER deposits 10 WETH
     *      2. Get account info: (totalDSCMinted, collateralValueInUSD)
     *      3. Check totalDSCMinted = 0 (we only deposited, didn't mint)
     *      4. Convert collateralValueInUSD back to tokens
     *      5. Check it equals original deposit amount (round-trip verification)
     *
     *      MATH (Mock ETH price = $2000):
     *      - Deposited: 10 ETH
     *      - collateralValueInUSD = 10 × $2000 = $20,000
     *      - getTokenAmountFromUsd($20,000) = $20,000 ÷ $2000 = 10 ETH ✓
     */
    function testDepositCollateralAndGetAccountInformation() public DepositCollateral {
        (uint256 totalDSCMinted, uint256 collateralValueInUSD) = dsce.getAccountInformation(USER);
        uint256 expectedDSCMinted = 0;
        assertEq(totalDSCMinted, expectedDSCMinted);
        uint256 expectedCollateralAmountFromUSD = dsce.getTokenAmountFromUsd(weth, collateralValueInUSD);
        assertEq(expectedCollateralAmountFromUSD, AMOUNT_COLLATERAL);
    }

    /**
     * @notice Tests that depositing collateral updates user's balance correctly
     * @dev Verifies s_collateralDeposited mapping is updated
     *
     *      TEST FLOW:
     *      1. USER deposits 10 WETH (via DepositCollateral modifier)
     *      2. Query getCollateralBalanceOfUser(USER, weth)
     *      3. Should equal AMOUNT_COLLATERAL (10 ETH)
     */
    function testDepositCollateralUpdatesBalance() public DepositCollateral {
        uint256 actualBalance = dsce.getCollateralBalanceOfUser(USER, weth);
        assertEq(actualBalance, AMOUNT_COLLATERAL);
    }

    /**
     * @notice Tests that depositing collateral emits CollateralDeposited event
     * @dev Verifies event is emitted with correct parameters
     *
     *      EVENT SIGNATURE:
     *      CollateralDeposited(address indexed user, address indexed token, uint256 indexed amount)
     *
     *      vm.expectEmit(true, true, true, false):
     *      - 1st true: check 1st indexed param (user)
     *      - 2nd true: check 2nd indexed param (token)
     *      - 3rd true: check 3rd indexed param (amount)
     *      - false: don't check non-indexed data (there is none)
     */
    function testDepositCollateralEmitsEvent() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);

        // Expect the event to be emitted with these exact values
        vm.expectEmit(true, true, true, false);
        emit CollateralDeposited(USER, weth, AMOUNT_COLLATERAL);

        dsce.depositCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    /**
     * @notice Tests successful DSC minting
     * @dev User deposits collateral first, then mints DSC within safe limits
     *
     *      MATH (Mock ETH price = $2000):
     *      - Deposited: 10 ETH = $20,000
     *      - Max mintable (50% threshold): $10,000 DSC
     *      - We mint: $100 DSC (safe amount)
     *      - Health factor = ($20,000 * 50%) / $100 = 100 (very healthy!)
     */
    function testMintDSCSuccess() public DepositCollateral {
        uint256 amountToMint = 100e18; // $100 DSC

        vm.prank(USER);
        dsce.mintDSC(amountToMint);

        uint256 userDSCBalance = dsc.balanceOf(USER);
        assertEq(userDSCBalance, amountToMint);
    }

    /**
     * @notice Tests that minting too much DSC reverts (health factor broken)
     * @dev User tries to mint more than their collateral allows
     *
     *      MATH (Mock ETH price = $2000):
     *      - Deposited: 10 ETH = $20,000
     *      - Max mintable (50% threshold): $10,000 DSC
     *      - We try to mint: $20,000 DSC (OVER LIMIT!)
     *      - Adjusted collateral = $20,000 × 50% = $10,000
     *      - Health factor = $10,000 / $20,000 = 0.5
     *      - In wei: 0.5 × 1e18 = 5e17
     *
     *      WHY abi.encodeWithSelector?
     *      - Error has a parameter: DSCEngine__HealthFactorIsBroken(uint256 healthFactor)
     *      - .selector alone only checks error NAME
     *      - abi.encodeWithSelector checks NAME + exact VALUE (5e17)
     *      - More precise test!
     */
    function testMintDSCRevertsIfHealthFactorBroken() public DepositCollateral {
        uint256 amountToMint = 20000e18;

        vm.prank(USER);
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__HealthFactorIsBroken.selector, 5e17));
        dsce.mintDSC(amountToMint);
    }

    /**
     * @notice Tests that minting zero DSC reverts
     * @dev moreThanZero modifier should catch this
     */
    function testMintDSCRevertsWithZeroAmount() public DepositCollateral {
        vm.prank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__AmountMustBeMoreThanZero.selector);
        dsce.mintDSC(0);
    }

    /**
     * @notice Tests the combo function that deposits AND mints in one tx
     * @dev Verifies both collateral balance and DSC balance are updated
     *
     *      WHY USE THIS FUNCTION?
     *      - Saves gas (1 tx instead of 2)
     *      - Better UX for users
     *
     *      MATH (Mock ETH price = $2000):
     *      - Deposit: 10 ETH = $20,000 collateral
     *      - Mint: $100 DSC
     *      - Health factor = ($20,000 * 50%) / $100 = 100 (healthy!)
     */
    function testDepositCollateralAndMintDSC() public {
        uint256 amountToMint = 100e18; // $100 DSC

        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDSC(weth, AMOUNT_COLLATERAL, amountToMint);
        vm.stopPrank();

        // Check collateral was deposited
        uint256 collateralBalance = dsce.getCollateralBalanceOfUser(USER, weth);
        assertEq(collateralBalance, AMOUNT_COLLATERAL);

        // Check DSC was minted
        uint256 dscBalance = dsc.balanceOf(USER);
        assertEq(dscBalance, amountToMint);
    }

    /**
     * @notice Tests successful collateral redemption (withdrawal)
     * @dev User deposits collateral, then withdraws it
     *
     *      SCENARIO: No DSC minted, so no health factor issues
     *      - Deposit 10 ETH
     *      - Redeem 10 ETH
     *      - Final balance = 0 in DSCEngine, 10 ETH back to USER
     */
    function testRedeemCollateralSuccess() public DepositCollateral {
        vm.startPrank(USER);
        dsce.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();

        // Check collateral was withdrawn
        uint256 collateralBalance = dsce.getCollateralBalanceOfUser(USER, weth);
        assertEq(collateralBalance, 0);

        // Check USER got their WETH back
        uint256 userWethBalance = ERC20Mock(weth).balanceOf(USER);
        assertEq(userWethBalance, AMOUNT_COLLATERAL);
    }

    /**
     * @notice Tests that redeeming too much collateral reverts (health factor broken)
     * @dev User has DSC debt, tries to withdraw too much collateral
     *
     *      MATH (Mock ETH price = $2000):
     *      - Deposit: 10 ETH = $20,000
     *      - Mint: $10,000 DSC (max allowed at 50% threshold)
     *      - Health factor = ($20,000 * 50%) / $10,000 = 1.0 (barely safe)
     *
     *      AFTER TRYING TO REDEEM 1 ETH:
     *      - New collateral: 9 ETH = $18,000
     *      - Adjusted collateral = $18,000 × 50% = $9,000
     *      - Health factor = $9,000 / $10,000 = 0.9
     *      - In wei: 0.9 × 1e18 = 9e17
     *
     *      WHY abi.encodeWithSelector?
     *      - Error has a parameter: DSCEngine__HealthFactorIsBroken(uint256 healthFactor)
     *      - abi.encodeWithSelector(ERROR.selector, value) checks both NAME + VALUE
     *      - We expect exact health factor of 9e17 (0.9)
     */
    function testRedeemCollateralRevertsIfHealthFactorBroken() public DepositCollateral {
        uint256 amountToMint = 10000e18;

        vm.startPrank(USER);
        dsce.mintDSC(amountToMint);

        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__HealthFactorIsBroken.selector, 9e17));
        dsce.redeemCollateral(weth, 1e18);
        vm.stopPrank();
    }

    /**
     * @notice Tests the combo function that burns DSC AND redeems collateral in one tx
     * @dev User closes their position: burn debt first, then withdraw collateral
     *
     *      SCENARIO:
     *      - USER deposits 10 ETH ($20,000 collateral)
     *      - USER mints $100 DSC (debt)
     *      - USER wants to close position completely
     *
     *      COMBO FUNCTION DOES:
     *      1. Burn $100 DSC (debt becomes $0)
     *      2. Redeem 10 ETH (collateral becomes $0)
     *
     *      RESULT: Position fully closed!
     */
    function testRedeemCollateralForDSC() public DepositCollateral {
        uint256 amountToMint = 100e18;

        vm.startPrank(USER);
        dsce.mintDSC(amountToMint);

        // USER must approve DSCEngine to burn their DSC
        dsc.approve(address(dsce), amountToMint);

        // Burn all DSC + Redeem all collateral
        dsce.redeemCollateralForDSC(weth, AMOUNT_COLLATERAL, amountToMint);
        vm.stopPrank();

        // Check DSC burned (debt = 0)
        uint256 userDSCBalance = dsc.balanceOf(USER);
        assertEq(userDSCBalance, 0);

        // Check collateral redeemed (back to USER)
        uint256 userWethBalance = ERC20Mock(weth).balanceOf(USER);
        assertEq(userWethBalance, AMOUNT_COLLATERAL);

        // Check DSCEngine has no collateral for USER
        uint256 collateralBalance = dsce.getCollateralBalanceOfUser(USER, weth);
        assertEq(collateralBalance, 0);
    }

    /**
     * @notice Tests successful DSC burning (paying back debt)
     * @dev User mints DSC, then burns some to reduce debt
     *
     *      SCENARIO:
     *      - USER deposits 10 ETH (collateral)
     *      - USER mints $100 DSC (debt)
     *      - USER burns $50 DSC (debt reduces to $50)
     *
     *      WHY BURN?
     *      - Reduces debt → improves health factor
     *      - Lets you withdraw more collateral later
     */
    function testBurnDSCSuccess() public DepositCollateral {
        uint256 amountToMint = 100e18;
        uint256 amountToBurn = 50e18;

        vm.startPrank(USER);
        dsce.mintDSC(amountToMint);

        // Approve DSCEngine to take DSC from USER's wallet
        dsc.approve(address(dsce), amountToBurn);

        dsce.burnDSC(amountToBurn);
        vm.stopPrank();

        // Check DSC balance reduced
        uint256 userDSCBalance = dsc.balanceOf(USER);
        assertEq(userDSCBalance, amountToMint - amountToBurn); // 100 - 50 = 50
    }

    /**
     * @notice Tests that burning zero DSC reverts
     * @dev moreThanZero modifier should catch this
     */
    function testBurnDSCRevertsWithZeroAmount() public DepositCollateral {
        vm.prank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__AmountMustBeMoreThanZero.selector);
        dsce.burnDSC(0);
    }

    /**
     * @notice Tests that you can't liquidate a healthy user
     * @dev Health factor >= 1.0 means user is safe, can't be liquidated
     *
     *      SCENARIO:
     *      - USER deposits 10 ETH ($20,000 collateral)
     *      - USER mints $100 DSC (very small debt)
     *      - Health factor = ($20,000 × 50%) / $100 = 100 (VERY HEALTHY!)
     *      - LIQUIDATOR tries to liquidate → REVERT!
     */
    function testLiquidateRevertsIfHealthFactorOk() public DepositCollateral {
        vm.prank(USER);
        dsce.mintDSC(100e18);

        // LIQUIDATOR tries to liquidate healthy USER
        vm.prank(LIQUIDATOR);
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__HealthFactorIsNotBroken.selector, 100e18));
        dsce.liquidate(weth, USER, 100e18);
    }

    /**
     * @notice Tests successful liquidation of an unhealthy user
     * @dev Price crash makes USER unhealthy, LIQUIDATOR can liquidate
     *
     *      SETUP:
     *      - USER deposits 10 ETH @ $2000 = $20,000 collateral
     *      - USER mints $8,000 DSC (below max to allow some liquidation room)
     *      - Health factor = ($20,000 × 50%) / $8,000 = 1.25 (safe)
     *
     *      PRICE CRASH:
     *      - ETH drops from $2000 → $1000
     *      - USER's collateral now = 10 ETH × $1000 = $10,000
     *      - Health factor = ($10,000 × 50%) / $8,000 = 0.625 (UNHEALTHY!)
     *
     *      LIQUIDATION:
     *      - LIQUIDATOR covers $2,000 DSC debt
     *      - LIQUIDATOR gets 2 ETH + 10% bonus = 2.2 ETH
     *      - USER's new collateral: 10 - 2.2 = 7.8 ETH = $7,800
     *      - USER's new debt: $8,000 - $2,000 = $6,000
     *      - New HF = ($7,800 × 50%) / $6,000 = 0.65 (improved!)
     */
    function testLiquidateSuccess() public {
        // Step 1: USER creates a risky position
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDSC(weth, AMOUNT_COLLATERAL, 8000e18);
        vm.stopPrank();

        // Step 2: Give LIQUIDATOR some ETH and DSC to work with
        ERC20Mock(weth).mint(LIQUIDATOR, 100e18);
        vm.startPrank(LIQUIDATOR);
        ERC20Mock(weth).approve(address(dsce), 100e18);
        dsce.depositCollateralAndMintDSC(weth, 100e18, 10000e18);
        vm.stopPrank();

        // Step 3: CRASH THE PRICE! ETH goes from $2000 → $1000
        MockV3Aggregator(wethUsdPriceFeed).updateAnswer(1000e8);

        // Step 4: LIQUIDATOR liquidates USER
        uint256 debtToCover = 2000e18; // Cover $2000 of USER's debt

        vm.startPrank(LIQUIDATOR);
        dsc.approve(address(dsce), debtToCover);
        dsce.liquidate(weth, USER, debtToCover);
        vm.stopPrank();

        // Check USER's debt reduced
        (uint256 userDebt,) = dsce.getAccountInformation(USER);
        assertEq(userDebt, 6000e18); // Was $8,000, now $6,000
    }

    /**
     * @notice Tests that liquidator gets 10% bonus
     * @dev Liquidator should receive more collateral than debt covered
     *
     *      MATH:
     *      - LIQUIDATOR covers $2,000 debt
     *      - At $1000/ETH, that's 2 ETH worth
     *      - 10% bonus = 0.2 ETH
     *      - Total received = 2.2 ETH
     */
    function testLiquidatorGetsBonus() public {
        // Step 1: USER creates risky position
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDSC(weth, AMOUNT_COLLATERAL, 8000e18);
        vm.stopPrank();

        // Step 2: Give LIQUIDATOR ETH and DSC
        ERC20Mock(weth).mint(LIQUIDATOR, 100e18);
        vm.startPrank(LIQUIDATOR);
        ERC20Mock(weth).approve(address(dsce), 100e18);
        dsce.depositCollateralAndMintDSC(weth, 100e18, 10000e18);
        vm.stopPrank();

        // Step 3: CRASH THE PRICE! $2000 → $1000
        MockV3Aggregator(wethUsdPriceFeed).updateAnswer(1000e8);

        // Record LIQUIDATOR's WETH balance before liquidation
        uint256 liquidatorWethBefore = ERC20Mock(weth).balanceOf(LIQUIDATOR);

        // Step 4: LIQUIDATOR liquidates
        uint256 debtToCover = 2000e18;

        vm.startPrank(LIQUIDATOR);
        dsc.approve(address(dsce), debtToCover);
        dsce.liquidate(weth, USER, debtToCover);
        vm.stopPrank();

        // Calculate expected bonus
        // $2000 at $1000/ETH = 2 ETH
        // 10% bonus = 0.2 ETH
        // Total = 2.2 ETH
        uint256 expectedWethReceived = 2.2e18;

        uint256 liquidatorWethAfter = ERC20Mock(weth).balanceOf(LIQUIDATOR);
        uint256 actualWethReceived = liquidatorWethAfter - liquidatorWethBefore;

        assertEq(actualWethReceived, expectedWethReceived);
    }

    /**
     * @notice Tests health factor calculation
     * @dev Verifies the formula: HF = (collateral × 50%) / debt
     *
     *      MATH (Mock ETH price = $2000):
     *      - Collateral: 10 ETH × $2000 = $20,000
     *      - Debt: $5,000 DSC
     *      - Adjusted collateral: $20,000 × 50% = $10,000
     *      - Health factor: $10,000 / $5,000 = 2.0
     *      - In wei: 2.0 × 1e18 = 2e18
     */
    function testHealthFactorCalculation() public DepositCollateral {
        uint256 amountToMint = 5000e18; // $5,000 DSC

        vm.prank(USER);
        dsce.mintDSC(amountToMint);

        uint256 healthFactor = dsce.getHealthFactor(USER);

        // HF = ($20,000 × 50%) / $5,000 = 2e18
        uint256 expectedHealthFactor = 2e18;
        assertEq(healthFactor, expectedHealthFactor);
    }

    /**
     * @notice Tests that user with 0 debt has infinite health factor
     * @dev When totalDSCMinted = 0, prevents division by zero by returning type(uint256).max
     *
     *      WHY THIS MATTERS:
     *      - If user deposits collateral but mints 0 DSC, they have no debt
     *      - Health factor = collateral / debt → would be division by zero!
     *      - Protocol returns type(uint256).max (infinite health) instead
     *      - This user can NEVER be liquidated (no debt = no risk)
     *
     *      SCENARIO:
     *      - USER deposits 10 ETH ($20,000 collateral)
     *      - USER mints 0 DSC (no debt)
     *      - Health factor should be infinite (type(uint256).max)
     */
    function testHealthFactorWithZeroDebt() public DepositCollateral {
        uint256 healthFactor = dsce.getHealthFactor(USER);

        // User has collateral but no debt → infinite health factor
        assertEq(healthFactor, type(uint256).max);
    }

    /**
     * @notice Tests that redeemCollateral emits CollateralRedeemed event
     * @dev Verifies event is emitted with correct parameters when withdrawing collateral
     *
     *      EVENT SIGNATURE:
     *      CollateralRedeemed(address indexed from, address indexed to, address indexed token, uint256 amount)
     *
     *      SCENARIO:
     *      - USER deposits 10 WETH
     *      - USER redeems 5 WETH
     *      - Event should emit: from=USER, to=USER, token=weth, amount=5e18
     */
    function testRedeemCollateralEmitsEvent() public DepositCollateral {
        uint256 amountToRedeem = 5e18;

        vm.startPrank(USER);

        // Expect the CollateralRedeemed event
        vm.expectEmit(true, true, true, true);
        emit CollateralRedeemed(USER, USER, weth, amountToRedeem);

        dsce.redeemCollateral(weth, amountToRedeem);
        vm.stopPrank();
    }

    /**
     * @notice Tests getCollateralTokens getter function
     * @dev Verifies it returns the correct array of allowed collateral tokens
     *
     *      EXPECTED RESULT:
     *      - Should return array with WETH and WBTC addresses
     *      - Order matters (same order as constructor input)
     */
    function testGetCollateralTokens() public view {
        address[] memory collateralTokens = dsce.getCollateralTokens();

        // Should have 2 tokens (WETH and WBTC)
        assertEq(collateralTokens.length, 2);

        // First token should be WETH
        assertEq(collateralTokens[0], weth);
    }

    /**
     * @notice Tests getDscAddress getter function
     * @dev Verifies it returns the correct DSC token contract address
     */
    function testGetDscAddress() public view {
        address dscAddress = dsce.getDscAddress();
        assertEq(dscAddress, address(dsc));
    }

    /**
     * @notice Tests getPriceFeedAddress getter function
     * @dev Verifies it returns the correct Chainlink price feed for WETH
     */
    function testGetPriceFeedAddress() public view {
        address priceFeed = dsce.getPriceFeedAddress(weth);
        assertEq(priceFeed, wethUsdPriceFeed);
    }

    /**
     * @notice Tests constant getters return correct values
     * @dev Verifies all protocol constants are accessible and correct
     *
     *      CONSTANTS TESTED:
     *      - LIQUIDATION_THRESHOLD = 50 (50% collateralization)
     *      - LIQUIDATION_BONUS = 10 (10% bonus for liquidators)
     *      - MIN_HEALTH_FACTOR = 1e18 (1.0 minimum safe health factor)
     *      - PRECISION = 1e18 (18 decimal precision)
     *      - ADDITIONAL_FEED_PRECISION = 1e10 (Chainlink adjustment)
     *      - LIQUIDATION_PRECISION = 100 (percentage calculations)
     */
    function testGetConstants() public view {
        assertEq(dsce.getLiquidationThreshold(), 50);
        assertEq(dsce.getLiquidationBonus(), 10);
        assertEq(dsce.getMinHealthFactor(), 1e18);
        assertEq(dsce.getPrecision(), 1e18);
        assertEq(dsce.getAdditionalFeedPrecision(), 1e10);
        assertEq(dsce.getLiquidationPrecision(), 100);
    }

    /**
     * @notice Tests that liquidation must improve target user's health factor
     * @dev Liquidation should revert if it doesn't improve the bad user's position
     *
     *      WHY THIS MATTERS:
     *      - Liquidation is meant to HELP the protocol stay healthy
     *      - If liquidation makes things WORSE, it should fail
     *      - Prevents malicious/useless liquidations
     *
     *      This test is tricky to trigger in practice because:
     *      - Normal liquidations ALWAYS improve health factor
     *      - You'd need weird edge cases (e.g., liquidating tiny amounts)
     *
     *      For demonstration, we'll rely on the existing successful liquidation
     *      test implicitly verifying improvement happens.
     */
    function testLiquidationImprovesHealthFactor() public {
        // Setup: USER creates risky position
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dsce), AMOUNT_COLLATERAL);
        dsce.depositCollateralAndMintDSC(weth, AMOUNT_COLLATERAL, 8000e18);
        vm.stopPrank();

        // Record initial health factor (will be < 1.0 after price crash)
        MockV3Aggregator(wethUsdPriceFeed).updateAnswer(1000e8); // Crash price
        uint256 startingHealthFactor = dsce.getHealthFactor(USER);

        // Setup: LIQUIDATOR gets collateral and DSC
        ERC20Mock(weth).mint(LIQUIDATOR, 100e18);
        vm.startPrank(LIQUIDATOR);
        ERC20Mock(weth).approve(address(dsce), 100e18);
        dsce.depositCollateralAndMintDSC(weth, 100e18, 10000e18);
        vm.stopPrank();

        // Liquidate
        uint256 debtToCover = 2000e18; // Cover 2000 DSC
        vm.startPrank(LIQUIDATOR);
        dsc.approve(address(dsce), debtToCover);
        dsce.liquidate(weth, USER, debtToCover);
        vm.stopPrank();

        // Check: Health factor improved after liquidation
        uint256 endingHealthFactor = dsce.getHealthFactor(USER);
        assert(endingHealthFactor > startingHealthFactor);
    }

    ///////////////////
    // Stale Price Tests (OracleLib Integration)
    ///////////////////

    /**
     * @notice Tests that getUSDValue reverts when oracle price is stale
     * @dev OracleLib integration test - verifies stale price protection works
     *
     *      SCENARIO:
     *      - Set oracle timestamp to 4 hours ago (> 3 hour timeout)
     *      - Call getUSDValue → should revert with OracleLib__StalePrice
     *
     *      WHY THIS MATTERS:
     *      If Chainlink oracle stops updating, using old prices could let
     *      attackers exploit the protocol. OracleLib protects against this.
     */
    function testGetUSDValueRevertsOnStalePrice() public {
        // Warp to reasonable timestamp first
        vm.warp(1 days);

        // Get current price
        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        // Set stale timestamp (4 hours ago - past the 3 hour timeout)
        uint256 staleTimestamp = block.timestamp - 4 hours;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        // Should revert with stale price error
        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsce.getUSDValue(weth, 1e18);
    }

    /**
     * @notice Tests that getTokenAmountFromUsd reverts when oracle price is stale
     * @dev Both price-dependent functions should be protected
     */
    function testGetTokenAmountFromUsdRevertsOnStalePrice() public {
        vm.warp(1 days);

        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        uint256 staleTimestamp = block.timestamp - 4 hours;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsce.getTokenAmountFromUsd(weth, 1000e18);
    }

    /**
     * @notice Tests that getAccountCollateralValue reverts when oracle is stale
     * @dev This function loops through collateral and calls getUSDValue internally
     */
    function testGetAccountCollateralValueRevertsOnStalePrice() public DepositCollateral {
        vm.warp(1 days);

        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        uint256 staleTimestamp = block.timestamp - 4 hours;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsce.getAccountCollateralValue(USER);
    }

    /**
     * @notice Tests that getHealthFactor reverts when oracle is stale
     * @dev Health factor needs collateral value which needs price
     */
    function testGetHealthFactorRevertsOnStalePrice() public DepositCollateral {
        vm.warp(1 days);

        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        uint256 staleTimestamp = block.timestamp - 4 hours;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsce.getHealthFactor(USER);
    }

    /**
     * @notice Tests that fresh price (within 3 hours) works correctly
     * @dev Sanity check - protocol should work normally with fresh oracle data
     */
    function testFreshPriceWorksCorrectly() public {
        vm.warp(1 days);

        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        // Set timestamp to 2 hours ago (within 3 hour window)
        uint256 freshTimestamp = block.timestamp - 2 hours;
        priceFeed.updateRoundData(1, currentPrice, freshTimestamp, freshTimestamp);

        // Should NOT revert - price is fresh
        uint256 value = dsce.getUSDValue(weth, 1e18);
        assert(value > 0);
    }

    /**
     * @notice Tests exact boundary - price at exactly 3 hours should still work
     * @dev Edge case: 3 hours is the limit, should pass
     */
    function testPriceAtExactTimeoutBoundaryWorks() public {
        vm.warp(1 days);

        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        // Set timestamp to exactly 3 hours ago (boundary)
        uint256 boundaryTimestamp = block.timestamp - 3 hours;
        priceFeed.updateRoundData(1, currentPrice, boundaryTimestamp, boundaryTimestamp);

        // Should NOT revert - exactly at boundary is still valid
        uint256 value = dsce.getUSDValue(weth, 1e18);
        assert(value > 0);
    }

    /**
     * @notice Tests that 1 second past timeout reverts
     * @dev Edge case: 3 hours + 1 second should fail
     */
    function testPriceOneSecondPastTimeoutReverts() public {
        vm.warp(1 days);

        MockV3Aggregator priceFeed = MockV3Aggregator(wethUsdPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        // Set timestamp to 3 hours + 1 second ago (just past boundary)
        uint256 justPastTimeout = block.timestamp - 3 hours - 1;
        priceFeed.updateRoundData(1, currentPrice, justPastTimeout, justPastTimeout);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsce.getUSDValue(weth, 1e18);
    }
}
