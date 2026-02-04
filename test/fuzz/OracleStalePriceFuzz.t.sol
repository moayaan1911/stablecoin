// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Test} from "forge-std/Test.sol";
import {DeployDSCEngine} from "script/DeployDSCEngine.s.sol";
import {DSCEngine} from "src/DSCEngine.sol";
import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
import {HelperConfig} from "script/HelperConfig.s.sol";
import {ERC20Mock} from "test/mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "test/mocks/MockV3Aggregator.sol";
import {OracleLib} from "src/libraries/OracleLib.sol";

/**
 * @title OracleStalePriceFuzz
 * @author moayaan.eth
 * @notice Fuzz tests for OracleLib integration with DSCEngine
 * @dev Tests that DSCEngine correctly reverts when Chainlink oracle data is stale
 *
 *      WHY THESE TESTS MATTER:
 *      If Chainlink oracle stops updating (network issues, hack, etc), the protocol
 *      could use STALE prices leading to exploits. OracleLib protects by reverting
 *      if price is > 3 hours old. These fuzz tests verify this integration works.
 */
contract OracleStalePriceFuzz is Test {
    DeployDSCEngine deployer;
    DSCEngine dsCEngine;
    DecentralizedStableCoin dsc;
    HelperConfig helperConfig;

    address weth;
    address wbtc;
    address wethPriceFeed;
    address wbtcPriceFeed;

    address public USER = makeAddr("USER");
    uint256 public constant MAX_COLLATERAL = type(uint96).max;
    uint256 public constant TIMEOUT = 3 hours;

    /**
     * @notice Deploys full DSC system for integration testing
     * @dev Warps to 365 days to avoid timestamp underflow when testing stale prices
     */
    function setUp() public {
        vm.warp(365 days);
        deployer = new DeployDSCEngine();
        (dsc, dsCEngine, helperConfig) = deployer.run();
        (wethPriceFeed, wbtcPriceFeed, weth, wbtc,) = helperConfig.activeNetworkConfig();
    }

    ///////////////////
    // Fuzz Tests
    ///////////////////

    /**
     * @notice Fuzz: getUSDValue reverts when oracle is stale
     * @param _collateralSeed Random seed to pick WETH or WBTC
     * @param _secondsStale Random stale duration (> 3 hours)
     */
    function testFuzzGetUsdValueRevertsOnStalePrice(uint256 _collateralSeed, uint256 _secondsStale) public {
        _secondsStale = bound(_secondsStale, TIMEOUT + 1, 30 days);

        // Pick collateral and its price feed
        (address collateral, MockV3Aggregator priceFeed) = _getCollateralAndFeed(_collateralSeed);

        // Get current price
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        // Make it stale
        uint256 staleTimestamp = block.timestamp - _secondsStale;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        // Should revert
        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsCEngine.getUSDValue(collateral, 1e18);
    }

    /**
     * @notice Fuzz: getTokenAmountFromUsd reverts when oracle is stale
     * @param _collateralSeed Random seed to pick WETH or WBTC
     * @param _secondsStale Random stale duration
     */
    function testFuzzGetTokenAmountRevertsOnStalePrice(uint256 _collateralSeed, uint256 _secondsStale) public {
        _secondsStale = bound(_secondsStale, TIMEOUT + 1, 30 days);

        (address collateral, MockV3Aggregator priceFeed) = _getCollateralAndFeed(_collateralSeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        uint256 staleTimestamp = block.timestamp - _secondsStale;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsCEngine.getTokenAmountFromUsd(collateral, 1000e18);
    }

    /**
     * @notice Fuzz: getAccountCollateralValue reverts when oracle is stale
     * @param _collateralSeed Random seed to pick WETH or WBTC
     * @param _amount Random deposit amount
     * @param _secondsStale Random stale duration
     * @dev depositCollateral itself doesn't need price, but getAccountCollateralValue does
     */
    function testFuzzGetAccountCollateralValueRevertsOnStalePrice(
        uint256 _collateralSeed,
        uint256 _amount,
        uint256 _secondsStale
    ) public {
        _secondsStale = bound(_secondsStale, TIMEOUT + 1, 30 days);
        _amount = bound(_amount, 1e18, MAX_COLLATERAL);

        (address collateral, MockV3Aggregator priceFeed) = _getCollateralAndFeed(_collateralSeed);

        // First deposit with fresh price
        vm.startPrank(USER);
        ERC20Mock(collateral).mint(USER, _amount);
        ERC20Mock(collateral).approve(address(dsCEngine), _amount);
        dsCEngine.depositCollateral(collateral, _amount);
        vm.stopPrank();

        // Now make oracle stale
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();
        uint256 staleTimestamp = block.timestamp - _secondsStale;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        // Getting collateral value should revert
        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsCEngine.getAccountCollateralValue(USER);
    }

    /**
     * @notice Fuzz: Fresh prices work correctly (sanity check)
     * @param _collateralSeed Random seed to pick WETH or WBTC
     * @param _secondsFresh Random fresh duration (0 to 3 hours)
     */
    function testFuzzFreshPriceWorks(uint256 _collateralSeed, uint256 _secondsFresh) public {
        _secondsFresh = bound(_secondsFresh, 0, TIMEOUT);

        (address collateral, MockV3Aggregator priceFeed) = _getCollateralAndFeed(_collateralSeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();

        // Set fresh timestamp
        uint256 freshTimestamp = block.timestamp - _secondsFresh;
        priceFeed.updateRoundData(1, currentPrice, freshTimestamp, freshTimestamp);

        // Should NOT revert
        uint256 value = dsCEngine.getUSDValue(collateral, 1e18);
        assert(value > 0);
    }

    /**
     * @notice Fuzz: Health factor check reverts when oracle is stale
     * @param _amount Random deposit amount
     * @param _secondsStale Random stale duration
     * @dev Tests that operations requiring health factor (like redeem) fail with stale price
     */
    function testFuzzHealthFactorRevertsOnStalePrice(uint256 _amount, uint256 _secondsStale) public {
        _amount = bound(_amount, 1e18, MAX_COLLATERAL);
        _secondsStale = bound(_secondsStale, TIMEOUT + 1, 30 days);

        // First deposit with fresh price
        vm.startPrank(USER);
        ERC20Mock(weth).mint(USER, _amount);
        ERC20Mock(weth).approve(address(dsCEngine), _amount);
        dsCEngine.depositCollateral(weth, _amount);
        vm.stopPrank();

        // Now make oracle stale
        MockV3Aggregator priceFeed = MockV3Aggregator(wethPriceFeed);
        (, int256 currentPrice,,,) = priceFeed.latestRoundData();
        uint256 staleTimestamp = block.timestamp - _secondsStale;
        priceFeed.updateRoundData(1, currentPrice, staleTimestamp, staleTimestamp);

        // Getting health factor should revert (it needs collateral value)
        vm.expectRevert(OracleLib.OracleLib__StalePrice.selector);
        dsCEngine.getHealthFactor(USER);
    }

    ///////////////////
    // Helper Functions
    ///////////////////

    /**
     * @notice Returns collateral address and its price feed based on seed
     * @param _seed Random seed (even = WETH, odd = WBTC)
     */
    function _getCollateralAndFeed(uint256 _seed)
        private
        view
        returns (address collateral, MockV3Aggregator priceFeed)
    {
        if (_seed % 2 == 0) {
            return (weth, MockV3Aggregator(wethPriceFeed));
        } else {
            return (wbtc, MockV3Aggregator(wbtcPriceFeed));
        }
    }
}
