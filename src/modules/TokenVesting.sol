// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title TokenVesting — Linear vesting with cliff for team token allocation
/// @notice Vests tokens linearly after a cliff period. Owner may revoke unvested
///         tokens if the contract was deployed as revocable.
contract TokenVesting is Ownable {
    using SafeERC20 for IERC20;

    // ═══════════════════════════════════════════════════════════════════
    // Events
    // ═══════════════════════════════════════════════════════════════════

    event TokensClaimed(address indexed beneficiary, uint256 amount);
    event VestingRevoked(address indexed token, uint256 unvestedReturned);

    // ═══════════════════════════════════════════════════════════════════
    // Errors
    // ═══════════════════════════════════════════════════════════════════

    error ZeroAddress();
    error ZeroDuration();
    error ZeroAmount();
    error CliffExceedsDuration();
    error NothingToClaim();
    error NotRevocable();
    error AlreadyRevoked();

    // ═══════════════════════════════════════════════════════════════════
    // State
    // ═══════════════════════════════════════════════════════════════════

    IERC20 public immutable token;
    address public immutable beneficiary;
    uint256 public immutable start;
    uint256 public immutable cliffEnd;
    uint256 public immutable duration;
    uint256 public immutable totalAmount;
    bool public immutable revocable;

    uint256 public claimed;
    bool public revoked;

    // ═══════════════════════════════════════════════════════════════════
    // Constructor
    // ═══════════════════════════════════════════════════════════════════

    /// @param _token       ERC-20 token to vest
    /// @param _beneficiary Address that will receive vested tokens
    /// @param _cliffDuration Seconds after start before any tokens are claimable
    /// @param _totalDuration Total vesting duration in seconds (includes cliff)
    /// @param _totalAmount  Total number of tokens to vest
    /// @param _revocable    Whether the owner can revoke unvested tokens
    constructor(
        address _token,
        address _beneficiary,
        uint256 _cliffDuration,
        uint256 _totalDuration,
        uint256 _totalAmount,
        bool _revocable
    ) Ownable(msg.sender) {
        if (_token == address(0)) revert ZeroAddress();
        if (_beneficiary == address(0)) revert ZeroAddress();
        if (_totalDuration == 0) revert ZeroDuration();
        if (_totalAmount == 0) revert ZeroAmount();
        if (_cliffDuration > _totalDuration) revert CliffExceedsDuration();

        token = IERC20(_token);
        beneficiary = _beneficiary;
        start = block.timestamp;
        cliffEnd = block.timestamp + _cliffDuration;
        duration = _totalDuration;
        totalAmount = _totalAmount;
        revocable = _revocable;
    }

    // ═══════════════════════════════════════════════════════════════════
    // Views
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Total tokens vested up to the current timestamp
    function vestedAmount() public view returns (uint256) {
        if (block.timestamp < cliffEnd) {
            return 0;
        }
        if (revoked) {
            // If revoked, vesting is frozen at the revocation snapshot.
            // The claimed amount + whatever was returned = totalAmount,
            // so vestedAmount = totalAmount - unvested at revocation.
            // We store the vested-at-revoke value indirectly:
            //   totalAmount - (unvested returned) = vested at revocation
            // But simpler: once revoked, no further vesting occurs.
            // We need to calculate based on the current claimed + remaining balance.
            uint256 remaining = token.balanceOf(address(this));
            return claimed + remaining;
        }
        uint256 elapsed = block.timestamp - start;
        if (elapsed >= duration) {
            return totalAmount;
        }
        return (totalAmount * elapsed) / duration;
    }

    /// @notice Tokens available to claim right now (vested minus already claimed)
    function claimable() public view returns (uint256) {
        return vestedAmount() - claimed;
    }

    // ═══════════════════════════════════════════════════════════════════
    // Actions
    // ═══════════════════════════════════════════════════════════════════

    /// @notice Beneficiary claims all currently-vested tokens
    function claim() external {
        uint256 amount = claimable();
        if (amount == 0) revert NothingToClaim();

        claimed += amount;
        token.safeTransfer(beneficiary, amount);

        emit TokensClaimed(beneficiary, amount);
    }

    /// @notice Owner revokes the vesting schedule, returning unvested tokens
    function revoke() external onlyOwner {
        if (!revocable) revert NotRevocable();
        if (revoked) revert AlreadyRevoked();

        uint256 vested = vestedAmount();
        uint256 unvested = totalAmount - vested;

        revoked = true;

        if (unvested > 0) {
            token.safeTransfer(owner(), unvested);
        }

        emit VestingRevoked(address(token), unvested);
    }
}
