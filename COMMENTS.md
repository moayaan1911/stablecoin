NOTE: IF A FILE ALREADY HAS COMMENTS, DO NOT OVERWRITE OR MODIFYTHEM. ONLY ADD COMMENTS WHERE THEY ARE MISSING.

## Overview

This document defines the commenting conventions for the codebase.

## Comment Types

### NETSCAPE Comments (Detailed)

Use `/** ... */` format in these 3 places ONLY:

1. **Start of contract** - Explain what the contract does
2. **Above constructors** - Explain initialization
3. **Above functions** - Explain what the function does

These should be detailed and easy to understand.

### Single-line Comments (Minimal)

Use `//` format ONLY where needed:

- Above complex variables (not every variable)
- Above modifiers (only if logic is unclear)
- Inside functions (only for tricky logic)

**DO NOT** comment obvious things. Only add comments where they genuinely help understanding.

## Examples

### Correct Usage

```solidity
/**
 * @title TokenVault
 * @author moayaan.eth
 * @notice Stores user tokens and handles withdrawals
 */
contract TokenVault {
    // Tracks locked tokens per user
    mapping(address => uint256) public lockedBalance;

    address public owner;

    /**
     * @notice Sets up the vault with an owner
     * @param _owner Address that can manage the vault
     */
    constructor(address _owner) {
        owner = _owner;
    }

    /**
     * @notice Withdraws tokens to the caller
     * @param amount How many tokens to withdraw
     * @return success True if withdrawal worked
     */
    function withdraw(uint256 amount) external returns (bool) {
        // Check user has enough balance before transfer
        require(lockedBalance[msg.sender] >= amount);
        lockedBalance[msg.sender] -= amount;
        return true;
    }
}
```

### Incorrect Usage

```solidity
// DO NOT comment every single variable
// The owner address
address public owner;
// The balance
uint256 public balance;

// DO NOT use single-line above functions
// Transfers tokens
function transfer() { }
```

## Summary

| Location         | Comment Style | When to Use           |
| ---------------- | ------------- | --------------------- |
| Contract top     | Netscape      | Always                |
| Constructors     | Netscape      | Always                |
| Functions        | Netscape      | Always                |
| Variables        | Single-line   | Only if complex       |
| Modifiers        | Single-line   | Only if unclear       |
| Inside functions | Single-line   | Only for tricky logic |
