// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title NotchToken — Fixed-supply ERC-20 governance/utility token for Notch Protocol
/// @notice 1 billion $NOTCH minted to deployer at construction. No further minting.
///         Supports burn() and burnFrom() for deflationary mechanics.
contract NotchToken is ERC20, ERC20Burnable, Ownable {
    uint256 public constant TOTAL_SUPPLY = 1_000_000_000 * 1e18;

    constructor() ERC20("Notch", "NOTCH") Ownable(msg.sender) {
        _mint(msg.sender, TOTAL_SUPPLY);
    }
}
