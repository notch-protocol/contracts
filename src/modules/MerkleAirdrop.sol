// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title MerkleAirdrop — Merkle-tree based token distribution for early users
/// @notice Users submit a proof to claim their allocation. Owner can sweep
///         unclaimed tokens after the claim deadline.
contract MerkleAirdrop is Ownable {
    using SafeERC20 for IERC20;

    // ═══════════════════════════════════════════════════════════════════
    // Events
    // ═══════════════════════════════════════════════════════════════════

    event Claimed(address indexed account, uint256 amount);
    event Swept(address indexed to, uint256 amount);

    // ═══════════════════════════════════════════════════════════════════
    // Errors
    // ═══════════════════════════════════════════════════════════════════

    error ZeroAddress();
    error ZeroRoot();
    error DeadlineInPast();
    error AlreadyClaimed();
    error InvalidProof();
    error DeadlineNotReached();
    error ClaimPeriodEnded();

    // ═══════════════════════════════════════════════════════════════════
    // State
    // ═══════════════════════════════════════════════════════════════════

    IERC20 public immutable token;
    bytes32 public immutable merkleRoot;
    uint256 public immutable claimDeadline;

    mapping(address => bool) private _claimed;

    // ═══════════════════════════════════════════════════════════════════
    // Constructor
    // ═══════════════════════════════════════════════════════════════════

    /// @param _token         ERC-20 token to distribute
    /// @param _merkleRoot    Root of the Merkle tree encoding (address, amount) leaves
    /// @param _claimDeadline Unix timestamp after which unclaimed tokens can be swept
    constructor(address _token, bytes32 _merkleRoot, uint256 _claimDeadline) Ownable(msg.sender) {
        if (_token == address(0)) revert ZeroAddress();
        if (_merkleRoot == bytes32(0)) revert ZeroRoot();
        if (_claimDeadline <= block.timestamp) revert DeadlineInPast();

        token = IERC20(_token);
        merkleRoot = _merkleRoot;
        claimDeadline = _claimDeadline;
    }

    // ═══════════════════════════════════════════════════════════════════
    // Views
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Whether `account` has already claimed
    function isClaimed(address account) external view returns (bool) {
        return _claimed[account];
    }

    /// @notice Verify a proof without claiming
    function verify(address account, uint256 amount, bytes32[] calldata proof) public view returns (bool) {
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(account, amount))));
        return MerkleProof.verify(proof, merkleRoot, leaf);
    }

    // ═══════════════════════════════════════════════════════════════════
    // Actions
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Claim airdrop tokens by providing a valid Merkle proof
    /// @param amount Number of tokens allocated to msg.sender
    /// @param proof  Merkle proof for (msg.sender, amount) leaf
    function claim(uint256 amount, bytes32[] calldata proof) external {
        if (block.timestamp > claimDeadline) revert ClaimPeriodEnded();
        if (_claimed[msg.sender]) revert AlreadyClaimed();
        if (!verify(msg.sender, amount, proof)) revert InvalidProof();

        _claimed[msg.sender] = true;
        token.safeTransfer(msg.sender, amount);

        emit Claimed(msg.sender, amount);
    }

    /// @notice Owner sweeps unclaimed tokens after the deadline
    function sweep() external onlyOwner {
        if (block.timestamp <= claimDeadline) revert DeadlineNotReached();

        uint256 remaining = token.balanceOf(address(this));
        token.safeTransfer(owner(), remaining);

        emit Swept(owner(), remaining);
    }
}
