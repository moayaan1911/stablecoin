//SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {DeployDSCEngine} from "script/DeployDSCEngine.s.sol";
import {DSCEngine} from "src/DSCEngine.sol";
import {HelperConfig} from "script/HelperConfig.s.sol";
import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {console} from "forge-std/console.sol";
import {Handler} from "./Handler.t.sol";

/**
 * @title Invariants (Handler-Based Invariant Testing)
 * @author moayaan.eth
 * @notice This is the PROPER way to do invariant/fuzz testing. Instead of targeting
 * DSCEngine directly (which causes most calls to revert), we target a Handler contract
 * that wraps DSCEngine functions with proper setup (minting tokens, approvals, etc).
 *
 * KEY DIFFERENCE from OpenInvariantsTest:
 * - targetContract(handler) instead of targetContract(dsCEngine)
 * - Handler ensures valid state setup before each DSCEngine call
 * - Actual meaningful state changes occur, truly stress-testing the invariant
 */
contract Invariants is StdInvariant, Test {
    DeployDSCEngine deployer;
    DSCEngine dsCEngine;
    HelperConfig helperConfig;
    DecentralizedStableCoin decentralizedStableCoin;
    Handler handler;

    address weth;
    address wbtc;

    /**
     * @notice Deploys contracts and sets Handler as the fuzz target
     * @dev The key insight: target the Handler, not DSCEngine directly.
     * Fuzzer calls random Handler functions which make valid DSCEngine calls.
     */
    function setUp() public {
        deployer = new DeployDSCEngine();
        (decentralizedStableCoin, dsCEngine, helperConfig) = deployer.run();
        (,, weth, wbtc,) = helperConfig.activeNetworkConfig();
        handler = new Handler(dsCEngine, decentralizedStableCoin);
        // Target Handler instead of DSCEngine - this is the magic!
        targetContract(address(handler));
    }

    /**
     * @notice Core protocol invariant: collateral value must always exceed DSC supply
     * @dev This is the most important invariant for a stablecoin protocol.
     * If total collateral (WETH + WBTC in USD) ever drops below total DSC minted,
     * the protocol becomes insolvent and DSC loses its dollar peg.
     *
     * With Handler-based testing, this actually gets stress-tested because:
     * - Handler.depositCollateral() successfully deposits real collateral
     * - Handler.mintDsc() (when added) will mint real DSC
     * - The fuzzer tries many combinations to break this invariant
     */
    function invariant_protocolMustHaveMoreValueThanTotalSupply() public view {
        // Get total DSC tokens in circulation
        uint256 totalSupply = decentralizedStableCoin.totalSupply();
        // Get how much WETH and WBTC the protocol holds as collateral
        uint256 totalwETHDeposited = IERC20(weth).balanceOf(address(dsCEngine));
        uint256 totalwbtcDeposited = IERC20(wbtc).balanceOf(address(dsCEngine));

        // Convert collateral amounts to USD value using Chainlink price feeds
        uint256 wethValue = dsCEngine.getUSDValue(weth, totalwETHDeposited);
        uint256 wbtcValue = dsCEngine.getUSDValue(wbtc, totalwbtcDeposited);

        console.log("wethValue", wethValue);
        console.log("wbtcValue", wbtcValue);
        console.log("totalSupply", totalSupply);

        // THE INVARIANT: Protocol must always be overcollateralized
        assert(wethValue + wbtcValue >= totalSupply);
    }

    /**
     * @notice Invariant: All getter functions should NEVER revert
     * @dev Getter functions are read-only and should always return a value.
     * If any getter reverts, it indicates a bug in the contract logic.
     * This test calls ALL public/external view functions to ensure they work
     * regardless of the protocol state.
     */
    function invariant_gettersShouldNotRevert() public view {
        // Pure getters - return constants, should NEVER fail
        dsCEngine.getLiquidationThreshold();
        dsCEngine.getLiquidationBonus();
        dsCEngine.getMinHealthFactor();
        dsCEngine.getPrecision();
        dsCEngine.getAdditionalFeedPrecision();
        dsCEngine.getLiquidationPrecision();

        // State getters - read from storage, should handle empty state gracefully
        dsCEngine.getCollateralTokens();
        dsCEngine.getDscAddress();

        // Token-specific getters - should work for valid collateral tokens
        dsCEngine.getPriceFeedAddress(weth);
        dsCEngine.getPriceFeedAddress(wbtc);
        dsCEngine.getUSDValue(weth, 1e18);
        dsCEngine.getUSDValue(wbtc, 1e18);
        dsCEngine.getTokenAmountFromUsd(weth, 1000e18);
        dsCEngine.getTokenAmountFromUsd(wbtc, 1000e18);

        // User-specific getters - should work for any address (even zero balances)
        dsCEngine.getAccountCollateralValue(msg.sender);
        dsCEngine.getCollateralBalanceOfUser(msg.sender, weth);
        dsCEngine.getCollateralBalanceOfUser(msg.sender, wbtc);
        dsCEngine.getHealthFactor(msg.sender);
        dsCEngine.getAccountInformation(msg.sender);
    }
}
