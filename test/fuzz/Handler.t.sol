// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Test} from "forge-std/Test.sol";
import {DSCEngine} from "src/DSCEngine.sol";
import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
import {ERC20Mock} from "lib/openzeppelin-contracts/contracts/mocks/token/ERC20Mock.sol";
import {MockV3Aggregator} from "lib/chainlink-brownie-contracts/contracts/src/v0.8/tests/MockV3Aggregator.sol";

/**
 * @title Handler
 * @author moayaan.eth
 * @notice Handler contract for invariant fuzz testing. Instead of calling DSCEngine
 * directly with random inputs (which mostly revert), this handler wraps DSCEngine
 * functions and ensures valid state setup before each call. The fuzzer targets this
 * handler, which then makes meaningful calls to DSCEngine.
 */
contract Handler is Test {
    DSCEngine public dsCEngine;
    DecentralizedStableCoin public decentralizedStableCoin;
    ERC20Mock public weth;
    ERC20Mock public wbtc;
    MockV3Aggregator public wethPriceFeed;
    MockV3Aggregator public wbtcPriceFeed;
    address[] public usersWhoDepositedCollateral;

    // Using uint96.max to prevent overflow when calculating USD values
    uint256 public constant MAX_COLLATERAL_AMOUNT = type(uint96).max;

    /**
     * @notice Initializes handler with deployed DSCEngine and DSC token
     * @param _dsCEngine The deployed DSCEngine contract to test
     * @param _decentralizedStableCoin The deployed DSC token contract
     */
    constructor(DSCEngine _dsCEngine, DecentralizedStableCoin _decentralizedStableCoin) {
        dsCEngine = _dsCEngine;
        decentralizedStableCoin = _decentralizedStableCoin;
        weth = ERC20Mock(dsCEngine.getCollateralTokens()[0]);
        wbtc = ERC20Mock(dsCEngine.getCollateralTokens()[1]);
        wethPriceFeed = MockV3Aggregator(dsCEngine.getPriceFeedAddress(address(weth)));
        wbtcPriceFeed = MockV3Aggregator(dsCEngine.getPriceFeedAddress(address(wbtc)));
    }

    /**
     * @notice Deposits collateral with proper setup (minting tokens & approval)
     * @dev Fuzzer calls this with random seed and amount. We bound the amount
     * and handle all setup so the call actually succeeds and changes state.
     * @param _collateralSeed Random seed to pick between WETH or WBTC
     * @param _amount Random amount that gets bounded to valid range
     */
    function depositCollateral(uint256 _collateralSeed, uint256 _amount) public {
        ERC20Mock collateral = _getCollateralFromSeed(_collateralSeed);
        // bound() ensures amount is between 1 and MAX, preventing zero-amount reverts
        _amount = bound(_amount, 1, MAX_COLLATERAL_AMOUNT);

        vm.startPrank(msg.sender);
        collateral.mint(msg.sender, _amount);
        collateral.approve(address(dsCEngine), _amount);
        dsCEngine.depositCollateral(address(collateral), _amount);
        vm.stopPrank();
        usersWhoDepositedCollateral.push(msg.sender);
    }

    // /**
    //  * @notice Mints DSC for a user who has previously deposited collateral
    //  * @dev Only mints for existing depositors to ensure there's collateral backing.
    //  * Calculates max mintable amount respecting 200% collateralization (50% threshold).
    //  * Uses int256 for maxAmount to handle negative values (already over-leveraged).
    //  * NOTE: This function can cause redeemCollateral to revert with HealthFactorBroken
    //  * if user tries to redeem after minting. Use fail_on_revert = false in foundry.toml.
    //  * @param _amount Random amount that gets bounded to safe minting range
    //  * @param _accountSeed Random seed to pick a user from depositors array
    //  */
    // function mintDSC(uint256 _amount, uint256 _accountSeed) public {
    //     // Can't mint if no one has deposited collateral yet
    //     if (usersWhoDepositedCollateral.length == 0) {
    //         return;
    //     }

    //     // Pick a random user who has deposited collateral
    //     address sender = usersWhoDepositedCollateral[_accountSeed % usersWhoDepositedCollateral.length];

    //     (uint256 totalDSCMinted, uint256 collateralValueinUSD) = dsCEngine.getAccountInformation(sender);

    //     // maxAmount = (collateral / 2) - alreadyMinted
    //     // Divided by 2 because 50% liquidation threshold means 200% collateralization required
    //     int256 maxAmount = (int256(collateralValueinUSD) / 2) - int256(totalDSCMinted);

    //     // If maxAmount < 0, user is already at or past their borrowing limit
    //     if (maxAmount < 0) {
    //         return;
    //     }

    //     _amount = bound(_amount, 0, uint256(maxAmount));

    //     // Skip if bound results in 0 (no room to mint)
    //     if (_amount == 0) {
    //         return;
    //     }

    //     vm.startPrank(sender);
    //     dsCEngine.mintDSC(_amount);
    //     vm.stopPrank();
    // }

    /**
     * @notice Redeems collateral for a user who has previously deposited
     * @dev Must check MAX_REDEEM_AMOUNT before bound() to avoid min > max error
     * @param _collateralSeed Random seed to pick between WETH or WBTC
     * @param _amount Random amount that gets bounded to user's actual balance
     */
    function redeemCollateral(uint256 _collateralSeed, uint256 _amount) public {
        ERC20Mock collateral = _getCollateralFromSeed(_collateralSeed);
        uint256 MAX_REDEEM_AMOUNT = dsCEngine.getCollateralBalanceOfUser(msg.sender, address(collateral));

        // Must check BEFORE bound() - if user has 0 collateral, bound(x, 1, 0) reverts!
        if (MAX_REDEEM_AMOUNT == 0) {
            return;
        }

        _amount = bound(_amount, 1, MAX_REDEEM_AMOUNT);

        vm.startPrank(msg.sender);
        dsCEngine.redeemCollateral(address(collateral), _amount);
        vm.stopPrank();
    }

    // THIS BREAKS THE PROTOCOL
    // function updateCollateralPrice(uint96 _newPrice) public {
    //     int256 newPrice = int256(uint256(_newPrice));
    //     wethPriceFeed.updateAnswer(newPrice);
    // }

    /**
     * @notice Converts random seed to a valid collateral token address
     * @dev Uses modulo 2 to randomly select WETH (even) or WBTC (odd)
     * @param _seed Random number from fuzzer
     * @return The selected collateral token (WETH or WBTC)
     */
    function _getCollateralFromSeed(uint256 _seed) private view returns (ERC20Mock) {
        if (_seed % 2 == 0) {
            return weth;
        } else {
            return wbtc;
        }
    }
}
