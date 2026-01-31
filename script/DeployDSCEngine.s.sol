// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Script} from "forge-std/Script.sol";
import {DSCEngine} from "src/DSCEngine.sol";
import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
import {HelperConfig} from "./HelperConfig.s.sol";
/**
 * @title DeployDSCEngine
 * @notice Deployment script for the entire DSC stablecoin system
 * @dev Deploys both DecentralizedStableCoin and DSCEngine, then transfers
 *      DSC ownership to the engine so only the engine can mint/burn tokens.
 *
 *      Run with: forge script script/DeployDSCEngine.s.sol --rpc-url <RPC> --broadcast
 */

contract DeployDSCEngine is Script {
    // Collateral token addresses (WETH, WBTC)
    address[] public tokenAddresses;
    // Chainlink price feed addresses for each collateral token
    address[] public priceFeedAddresses;

    /**
     * @notice Deploys the complete DSC system
     * @return dsc The deployed stablecoin contract
     * @return engine The deployed engine that controls minting/burning
     * @dev Deployment flow:
     *      1. Get network config (real addresses on Sepolia, mocks on Anvil)
     *      2. Deploy DSC with deployer as temporary owner (OpenZeppelin v5 requires this)
     *      3. Deploy DSCEngine with collateral tokens and price feeds
     *      4. Transfer DSC ownership to engine (so only engine can mint/burn)
     */
    function run() external returns (DecentralizedStableCoin, DSCEngine, HelperConfig) {
        // Get network-specific addresses (Sepolia uses real, Anvil uses mocks)
        HelperConfig helperConfig = new HelperConfig();
        // Destructure all config values from the active network
        (address wethUsdPriceFeed, address wbtcUsdPriceFeed, address weth, address wbtc, uint256 deployerKey) =
            helperConfig.activeNetworkConfig();

        // Set up arrays for DSCEngine constructor
        tokenAddresses = [weth, wbtc];
        priceFeedAddresses = [wethUsdPriceFeed, wbtcUsdPriceFeed];

        // Start broadcasting transactions with the deployer's private key
        vm.startBroadcast(deployerKey);

        // WHY vm.addr(deployerKey) INSTEAD OF msg.sender?
        // OpenZeppelin v5 needs explicit owner address in constructor
        // Problem: In tests, vm.startBroadcast(deployerKey) doesn't change msg.sender
        //          but transferOwnership() IS called by deployerKey address
        //          So: owner = msg.sender (wrong address) != caller of transferOwnership (deployerKey)
        //          Result: OwnableUnauthorizedAccount error!
        // Fix: vm.addr(deployerKey) converts private key to address, so owner matches caller
        DecentralizedStableCoin dsc = new DecentralizedStableCoin(vm.addr(deployerKey));

        // Deploy engine with collateral tokens, price feeds, and DSC address
        DSCEngine engine = new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));

        // Transfer DSC ownership from deployer to engine (now only engine can mint/burn)
        dsc.transferOwnership(address(engine));

        vm.stopBroadcast();
        return (dsc, engine, helperConfig);
    }
}
