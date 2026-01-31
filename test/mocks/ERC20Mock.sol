// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title ERC20Mock
 * @notice A mock ERC20 token for testing collateral assets like WETH and WBTC
 * @dev Extends OpenZeppelin's ERC20 and exposes internal functions so tests can:
 *      - Mint tokens to simulate users getting collateral
 *      - Burn tokens to simulate removing collateral
 *      - Manually transfer and approve without normal approval checks
 *      - Easily set up test scenarios without needing real WETH/WBTC
 *
 *      In your DSCEngine tests, you'll deploy MockERC20 instances and use them
 *      as the collateral tokens. Your tests can then mint tokens to user accounts
 *      and test the deposit/withdrawal/liquidation flows.
 */
contract ERC20Mock is ERC20 {
    /**
     * @notice Creates a mock ERC20 token with initial supply
     * @param name The token name (e.g., "Wrapped Ether")
     * @param symbol The token symbol (e.g., "WETH")
     * @param initialAccount Address that receives the initial supply
     * @param initialBalance How many tokens to mint to initialAccount
     * @dev Example: ERC20Mock("Wrapped Ether", "WETH", testUser, 1000e18)
     *      creates a WETH mock with 1000 tokens in testUser's account
     */
    constructor(string memory name, string memory symbol, address initialAccount, uint256 initialBalance)
        payable
        ERC20(name, symbol)
    {
        _mint(initialAccount, initialBalance);
    }

    /**
     * @notice Mints tokens to an account - use this in tests to give users collateral
     * @param account Address to receive new tokens
     * @param amount How many tokens to mint
     * @dev Example: mockWeth.mint(userAddress, 100e18) gives user 100 WETH for testing
     */
    function mint(address account, uint256 amount) public {
        _mint(account, amount);
    }

    /**
     * @notice Burns tokens from an account - simulates removing collateral
     * @param account Address to burn tokens from
     * @param amount How many tokens to burn
     * @dev Used in tests to simulate liquidations or token removal
     */
    function burn(address account, uint256 amount) public {
        _burn(account, amount);
    }

    /**
     * @notice Transfers tokens from one account to another without approval checks
     * @param from Address tokens are transferred from
     * @param to Address tokens are transferred to
     * @param value Amount to transfer
     * @dev Bypasses normal approval mechanism. Used in tests to set up
     *      specific token distribution scenarios without approval calls.
     */
    function transferInternal(address from, address to, uint256 value) public {
        _transfer(from, to, value);
    }

    /**
     * @notice Approves spending without normal restrictions
     * @param owner Address that owns the tokens
     * @param spender Address allowed to spend the tokens
     * @param value Amount spender is approved for
     * @dev Used in tests to manually set allowances for testing flows
     */
    function approveInternal(address owner, address spender, uint256 value) public {
        _approve(owner, spender, value);
    }
}
