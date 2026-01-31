// SPDX-License-Identifier: MIT

pragma solidity ^0.8.18;

import {ERC20, ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title DecentralizedStableCoin
 * @author moayaan.eth
 * @notice Decentralized stablecoin that is:
 *         - Algorithmic: No centralized minting
 *         - Exogenous: Backed by wETH & wBTC collateral
 *         - Relative stability: pegged to USD via OverCollateralization
 * @dev ERC20 implementation of the DecentralizedStableCoin to be controlled by the DSCEngine contract
 */
contract DecentralizedStableCoin is ERC20Burnable, Ownable {
    // Custom errors for gas-efficient reverts
    error DecentralizedStableCoin__BurnAmountMustBeMoreThanZero();
    error DecentralizedStableCoin__BurnAmountExceedsBalance();
    error DecentralizedStableCoin__NotZeroAddress();
    error DecentralizedStableCoin__MintAmountMustBeMoreThanZero();

    // Initializes DSC with name/symbol, sets owner to DSCEngine
    constructor(address _initialOwner) ERC20("DecentralizedStableCoin", "DSC") Ownable(_initialOwner) {}

    /**
     * @notice Burns DSC tokens from the caller
     * @param _amount Number of tokens to burn
     * @dev Only callable by owner (DSCEngine)
     */
    function burn(uint256 _amount) public override onlyOwner {
        if (_amount <= 0) {
            revert DecentralizedStableCoin__BurnAmountMustBeMoreThanZero();
        }
        if (_amount > balanceOf(msg.sender)) {
            revert DecentralizedStableCoin__BurnAmountExceedsBalance();
        }
        super.burn(_amount);
    }

    /**
     * @notice Mints new DSC tokens to a recipient
     * @param _to Address to receive minted tokens
     * @param _amount Number of tokens to mint
     * @return true if minting succeeded
     * @dev Only callable by owner (DSCEngine)
     */
    function mint(address _to, uint256 _amount) external onlyOwner returns (bool) {
        if (_to == address(0)) {
            revert DecentralizedStableCoin__NotZeroAddress();
        }
        if (_amount <= 0) {
            revert DecentralizedStableCoin__MintAmountMustBeMoreThanZero();
        }
        _mint(_to, _amount);
        return true;
    }
}
