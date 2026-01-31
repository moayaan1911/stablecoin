// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {Script} from "forge-std/Script.sol";
import {MockV3Aggregator} from "test/mocks/MockV3Aggregator.sol";
import {ERC20Mock} from "test/mocks/ERC20Mock.sol";

/**
 * @title HelperConfig
 * @notice Manages network-specific deployment configurations
 * @dev This contract handles the difference between deploying on:
 *      - Testnets (like Sepolia): Uses real Chainlink feeds and token addresses
 *      - Local Anvil: Deploys mock price feeds and ERC20 tokens
 *
 *      When you deploy DSCEngine, this contract provides the correct addresses
 *      based on which network you're on. This makes deployment scripts work
 *      across different chains without hardcoding addresses everywhere.
 */
contract HelperConfig is Script {
    // Holds all the addresses needed to deploy DSCEngine on a specific network
    struct NetworkConfig {
        address wethUsdPriceFeed;
        address wbtcUsdPriceFeed;
        address weth;
        address wbtc;
        uint256 deployerKey;
    }

    // Number of decimals for mock price feeds (matches real Chainlink USD feeds)
    uint8 public constant DECIMALS = 8;
    // Mock ETH price: $2000
    int256 public constant ETH_USD_PRICE = 2000e8;
    // Mock BTC price: $1000
    int256 public constant BTC_USD_PRICE = 1000e8;
    // Default Anvil test private key (publicly known, never use on mainnet!)
    uint256 public DEFAULT_ANVIL_PRIVATE_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    // The configuration being used (set based on chain ID in constructor)
    NetworkConfig public activeNetworkConfig;

    /**
     * @notice Automatically selects the right config based on the current chain
     * @dev Checks block.chainid and picks:
     *      - Sepolia (11155111): Use real Chainlink feeds and WETH/WBTC addresses
     *      - Anything else: Deploy local mocks on Anvil
     */
    constructor() {
        if (block.chainid == 11155111) {
            activeNetworkConfig = getSepoliaEthConfig();
        } else {
            activeNetworkConfig = getOrCreateEthAnvilConfig();
        }
    }

    /**
     * @notice Returns Sepolia testnet configuration with real addresses
     * @return sepoliaNetworkConfig Config with real Chainlink feeds and WETH/WBTC addresses
     * @dev These are actual deployed contracts on Sepolia. The deployer key comes
     *      from your .env file's PRIVATE_KEY variable.
     */
    function getSepoliaEthConfig() public view returns (NetworkConfig memory sepoliaNetworkConfig) {
        sepoliaNetworkConfig = NetworkConfig({
            wethUsdPriceFeed: 0x694AA1769357215DE4FAC081bf1f309aDC325306, // ETH / USD
            wbtcUsdPriceFeed: 0x1b44F3514812d835EB1BDB0acB33d3fA3351Ee43,
            weth: 0xdd13E55209Fd76AfE204dBda4007C227904f0a81,
            wbtc: 0x8f3Cf7ad23Cd3CaDbD9735AFf958023239c6A063,
            deployerKey: vm.envUint("PRIVATE_KEY")
        });
    }

    /**
     * @notice Creates local Anvil config by deploying mock contracts
     * @return anvilNetworkConfig Config with newly deployed mocks for testing
     * @dev Deploys:
     *      - Two MockV3Aggregators for ETH/USD and BTC/USD prices
     *      - Two ERC20Mocks for WETH and WBTC collateral tokens
     *
     *      Uses caching: if mocks already deployed, returns existing config.
     *      The deployer gets 1000 tokens of each mock for testing.
     */
    function getOrCreateEthAnvilConfig() public returns (NetworkConfig memory anvilNetworkConfig) {
        // Check if we already deployed mocks (avoid duplicate deployments)
        if (activeNetworkConfig.wethUsdPriceFeed != address(0)) {
            return activeNetworkConfig;
        }
        vm.startBroadcast();
        MockV3Aggregator ethUsdPriceFeed = new MockV3Aggregator(DECIMALS, ETH_USD_PRICE);
        ERC20Mock wethMock = new ERC20Mock("WETH", "WETH", msg.sender, 1000e8);

        MockV3Aggregator btcUsdPriceFeed = new MockV3Aggregator(DECIMALS, BTC_USD_PRICE);
        ERC20Mock wbtcMock = new ERC20Mock("WBTC", "WBTC", msg.sender, 1000e8);
        vm.stopBroadcast();

        anvilNetworkConfig = NetworkConfig({
            wethUsdPriceFeed: address(ethUsdPriceFeed), // ETH / USD
            wbtcUsdPriceFeed: address(btcUsdPriceFeed),
            weth: address(wethMock),
            wbtc: address(wbtcMock),
            deployerKey: DEFAULT_ANVIL_PRIVATE_KEY
        });
    }
}
