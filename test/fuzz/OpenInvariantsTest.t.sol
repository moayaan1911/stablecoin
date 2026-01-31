// //SPDX-License-Identifier: MIT
// pragma solidity ^0.8.18;

// import {Test} from "forge-std/Test.sol";
// import {StdInvariant} from "forge-std/StdInvariant.sol";
// import {DeployDSCEngine} from "script/DeployDSCEngine.s.sol";
// import {DSCEngine} from "src/DSCEngine.sol";
// import {HelperConfig} from "script/HelperConfig.s.sol";
// import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
// import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
// import {console} from "forge-std/console.sol";

// /**
//  * @title InvariantsTest (Open Invariant Testing - DEPRECATED)
//  * @author moayaan.eth
//  * @notice This is an OPEN invariant test where we target DSCEngine directly.
//  * The fuzzer calls random functions with random parameters on DSCEngine.
//  *
//  * PROBLEM: Most random calls revert because:
//  * - Random addresses don't have tokens to deposit
//  * - Random addresses haven't approved token transfers
//  * - Random mint amounts break health factor requirements
//  *
//  * RESULT: Test passes but doesn't prove much since no meaningful state changes occur.
//  * This is why we moved to Handler-based invariant testing (see Handler.t.sol).
//  */
// contract InvariantsTest is StdInvariant, Test {
//     DeployDSCEngine deployer;
//     DSCEngine dsCEngine;
//     HelperConfig helperConfig;
//     DecentralizedStableCoin decentralizedStableCoin;

//     address weth;
//     address wbtc;

//     /**
//      * @notice Deploys all contracts and sets DSCEngine as the fuzz target
//      * @dev targetContract() tells Foundry which contract to call randomly
//      */
//     function setUp() public {
//         deployer = new DeployDSCEngine();
//         (decentralizedStableCoin, dsCEngine, helperConfig) = deployer.run();
//         (,, weth, wbtc,) = helperConfig.activeNetworkConfig();
//         // This targets DSCEngine directly - fuzzer will call random functions
//         targetContract(address(dsCEngine));
//     }

//     /**
//      * @notice Core protocol invariant: collateral value must always exceed DSC supply
//      * @dev This invariant ensures the stablecoin is always overcollateralized.
//      * If this breaks, the protocol is insolvent and DSC loses its peg.
//      *
//      * NOTE: With open testing, this always passes trivially (0 >= 0) because
//      * random calls don't successfully deposit collateral or mint DSC.
//      */
//     function invariant_protocolMustHaveMoreValueThanTotalSupply() public view {
//         // Get total DSC tokens in circulation
//         uint256 totalSupply = decentralizedStableCoin.totalSupply();
//         // Get how much WETH and WBTC the protocol holds as collateral
//         uint256 totalwETHDeposited = IERC20(weth).balanceOf(address(dsCEngine));
//         uint256 totalwbtcDeposited = IERC20(wbtc).balanceOf(address(dsCEngine));

//         // Convert collateral amounts to USD value
//         uint256 wethValue = dsCEngine.getUSDValue(weth, totalwETHDeposited);
//         uint256 wbtcValue = dsCEngine.getUSDValue(wbtc, totalwbtcDeposited);

//         console.log("wethValue", wethValue);
//         console.log("wbtcValue", wbtcValue);
//         console.log("totalSupply", totalSupply);

//         // THE INVARIANT: Protocol must always be overcollateralized
//         assert(wethValue + wbtcValue >= totalSupply);
//     }
// }
