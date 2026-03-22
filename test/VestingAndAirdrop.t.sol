// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {NotchToken} from "../src/modules/NotchToken.sol";
import {TokenVesting} from "../src/modules/TokenVesting.sol";
import {MerkleAirdrop} from "../src/modules/MerkleAirdrop.sol";

contract VestingAndAirdropTest is Test {
    NotchToken public token;
    TokenVesting public vesting;
    MerkleAirdrop public airdrop;

    address public deployer = makeAddr("deployer");
    address public beneficiary = makeAddr("beneficiary");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public charlie = makeAddr("charlie");

    uint256 public constant TEAM_ALLOCATION = 150_000_000 * 1e18; // 15% of 1B
    uint256 public constant AIRDROP_ALLOCATION = 100_000_000 * 1e18; // 10% of 1B
    uint256 public constant CLIFF = 180 days;
    uint256 public constant DURATION = 730 days; // 2 years
    uint256 public constant CLAIM_WINDOW = 90 days;

    // ─── Merkle tree data ────────────────────────────────────────────
    // We build a small Merkle tree: alice=1000e18, bob=2000e18, charlie=500e18
    // Leaves use double-hash: keccak256(bytes.concat(keccak256(abi.encode(account, amount))))

    uint256 public aliceAmount = 1_000 * 1e18;
    uint256 public bobAmount = 2_000 * 1e18;
    uint256 public charlieAmount = 500 * 1e18;

    bytes32 public merkleRoot;
    bytes32[] public aliceProof;
    bytes32[] public bobProof;
    bytes32[] public charlieProof;

    function _leaf(address account, uint256 amount) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(account, amount))));
    }

    function _buildMerkleTree() internal {
        // 3 leaves → pad to 4 for a balanced tree (duplicate last)
        bytes32 leafA = _leaf(alice, aliceAmount);
        bytes32 leafB = _leaf(bob, bobAmount);
        bytes32 leafC = _leaf(charlie, charlieAmount);

        // Layer 1: hash pairs
        bytes32 hashAB = _hashPair(leafA, leafB);
        bytes32 hashCC = _hashPair(leafC, leafC); // pad with duplicate

        // Root
        merkleRoot = _hashPair(hashAB, hashCC);

        // Proofs
        // Alice: sibling = leafB, then hashCC
        aliceProof = new bytes32[](2);
        aliceProof[0] = leafB;
        aliceProof[1] = hashCC;

        // Bob: sibling = leafA, then hashCC
        bobProof = new bytes32[](2);
        bobProof[0] = leafA;
        bobProof[1] = hashCC;

        // Charlie: sibling = leafC (duplicate), then hashAB
        charlieProof = new bytes32[](2);
        charlieProof[0] = leafC;
        charlieProof[1] = hashAB;
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function setUp() public {
        _buildMerkleTree();

        vm.startPrank(deployer);

        token = new NotchToken();

        // Deploy vesting (revocable)
        vesting = new TokenVesting(
            address(token),
            beneficiary,
            CLIFF,
            DURATION,
            TEAM_ALLOCATION,
            true // revocable
        );
        token.transfer(address(vesting), TEAM_ALLOCATION);

        // Deploy airdrop
        airdrop = new MerkleAirdrop(
            address(token),
            merkleRoot,
            block.timestamp + CLAIM_WINDOW
        );
        token.transfer(address(airdrop), AIRDROP_ALLOCATION);

        vm.stopPrank();
    }

    // ═══════════════════════════════════════════════════════════════════
    // Vesting Tests
    // ═══════════════════════════════════════════════════════════════════

    function test_vesting_no_claim_before_cliff() public {
        // Warp to just before cliff ends
        vm.warp(block.timestamp + CLIFF - 1);

        assertEq(vesting.vestedAmount(), 0);
        assertEq(vesting.claimable(), 0);

        vm.prank(beneficiary);
        vm.expectRevert(TokenVesting.NothingToClaim.selector);
        vesting.claim();
    }

    function test_vesting_partial_claim_after_cliff() public {
        // Warp to exactly halfway through total duration
        uint256 halfDuration = DURATION / 2;
        vm.warp(block.timestamp + halfDuration);

        uint256 expectedVested = (TEAM_ALLOCATION * halfDuration) / DURATION;
        assertEq(vesting.vestedAmount(), expectedVested);
        assertEq(vesting.claimable(), expectedVested);

        uint256 balBefore = token.balanceOf(beneficiary);

        vm.prank(beneficiary);
        vesting.claim();

        assertEq(token.balanceOf(beneficiary), balBefore + expectedVested);
        assertEq(vesting.claimed(), expectedVested);
        assertEq(vesting.claimable(), 0);
    }

    function test_vesting_full_claim_at_end() public {
        // Warp past total duration
        vm.warp(block.timestamp + DURATION + 1);

        assertEq(vesting.vestedAmount(), TEAM_ALLOCATION);
        assertEq(vesting.claimable(), TEAM_ALLOCATION);

        vm.prank(beneficiary);
        vesting.claim();

        assertEq(token.balanceOf(beneficiary), TEAM_ALLOCATION);
        assertEq(vesting.claimed(), TEAM_ALLOCATION);
        assertEq(vesting.claimable(), 0);
    }

    function test_vesting_multiple_claims() public {
        // First claim at cliff
        vm.warp(block.timestamp + CLIFF);

        uint256 firstVested = (TEAM_ALLOCATION * CLIFF) / DURATION;

        vm.prank(beneficiary);
        vesting.claim();
        assertEq(token.balanceOf(beneficiary), firstVested);

        // Second claim at 75% duration
        uint256 threeFourths = (DURATION * 3) / 4;
        vm.warp(block.timestamp + threeFourths - CLIFF); // already warped by CLIFF

        uint256 totalVestedNow = (TEAM_ALLOCATION * threeFourths) / DURATION;
        uint256 secondClaimable = totalVestedNow - firstVested;

        vm.prank(beneficiary);
        vesting.claim();
        assertEq(token.balanceOf(beneficiary), totalVestedNow);
        assertEq(vesting.claimed(), totalVestedNow);
    }

    function test_vesting_revoke() public {
        // Warp to halfway
        uint256 halfDuration = DURATION / 2;
        vm.warp(block.timestamp + halfDuration);

        uint256 vestedAtRevoke = vesting.vestedAmount();
        uint256 unvested = TEAM_ALLOCATION - vestedAtRevoke;
        uint256 ownerBalBefore = token.balanceOf(deployer);

        vm.prank(deployer);
        vm.expectEmit(true, false, false, true);
        emit TokenVesting.VestingRevoked(address(token), unvested);
        vesting.revoke();

        assertTrue(vesting.revoked());
        // Unvested tokens returned to owner
        assertEq(token.balanceOf(deployer), ownerBalBefore + unvested);

        // Beneficiary can still claim what was vested
        vm.prank(beneficiary);
        vesting.claim();
        assertEq(token.balanceOf(beneficiary), vestedAtRevoke);
    }

    function test_vesting_revoke_twice_reverts() public {
        vm.warp(block.timestamp + DURATION / 2);

        vm.startPrank(deployer);
        vesting.revoke();

        vm.expectRevert(TokenVesting.AlreadyRevoked.selector);
        vesting.revoke();
        vm.stopPrank();
    }

    function test_vesting_non_revocable() public {
        vm.startPrank(deployer);
        TokenVesting nonRevocable = new TokenVesting(
            address(token),
            beneficiary,
            CLIFF,
            DURATION,
            1_000 * 1e18,
            false
        );
        token.transfer(address(nonRevocable), 1_000 * 1e18);

        vm.expectRevert(TokenVesting.NotRevocable.selector);
        nonRevocable.revoke();
        vm.stopPrank();
    }

    function test_vesting_only_owner_can_revoke() public {
        vm.prank(alice);
        vm.expectRevert();
        vesting.revoke();
    }

    function test_vesting_claim_emits_event() public {
        vm.warp(block.timestamp + DURATION);

        vm.prank(beneficiary);
        vm.expectEmit(true, false, false, true);
        emit TokenVesting.TokensClaimed(beneficiary, TEAM_ALLOCATION);
        vesting.claim();
    }

    // ═══════════════════════════════════════════════════════════════════
    // Airdrop Tests
    // ═══════════════════════════════════════════════════════════════════

    function test_airdrop_valid_claim() public {
        uint256 balBefore = token.balanceOf(alice);

        vm.prank(alice);
        airdrop.claim(aliceAmount, aliceProof);

        assertEq(token.balanceOf(alice), balBefore + aliceAmount);
        assertTrue(airdrop.isClaimed(alice));
    }

    function test_airdrop_double_claim_prevented() public {
        vm.startPrank(alice);
        airdrop.claim(aliceAmount, aliceProof);

        vm.expectRevert(MerkleAirdrop.AlreadyClaimed.selector);
        airdrop.claim(aliceAmount, aliceProof);
        vm.stopPrank();
    }

    function test_airdrop_invalid_proof_rejected() public {
        // Alice tries to claim with Bob's proof
        vm.prank(alice);
        vm.expectRevert(MerkleAirdrop.InvalidProof.selector);
        airdrop.claim(aliceAmount, bobProof);
    }

    function test_airdrop_wrong_amount_rejected() public {
        // Alice tries to claim a different amount
        vm.prank(alice);
        vm.expectRevert(MerkleAirdrop.InvalidProof.selector);
        airdrop.claim(9999 * 1e18, aliceProof);
    }

    function test_airdrop_multiple_users_claim() public {
        vm.prank(alice);
        airdrop.claim(aliceAmount, aliceProof);

        vm.prank(bob);
        airdrop.claim(bobAmount, bobProof);

        vm.prank(charlie);
        airdrop.claim(charlieAmount, charlieProof);

        assertEq(token.balanceOf(alice), aliceAmount);
        assertEq(token.balanceOf(bob), bobAmount);
        assertEq(token.balanceOf(charlie), charlieAmount);
    }

    function test_airdrop_verify_without_claiming() public view {
        assertTrue(airdrop.verify(alice, aliceAmount, aliceProof));
        assertTrue(airdrop.verify(bob, bobAmount, bobProof));
        assertFalse(airdrop.verify(alice, bobAmount, aliceProof));
    }

    function test_airdrop_claim_emits_event() public {
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit MerkleAirdrop.Claimed(alice, aliceAmount);
        airdrop.claim(aliceAmount, aliceProof);
    }

    function test_airdrop_claim_after_deadline_reverts() public {
        vm.warp(block.timestamp + CLAIM_WINDOW + 1);

        vm.prank(alice);
        vm.expectRevert(MerkleAirdrop.ClaimPeriodEnded.selector);
        airdrop.claim(aliceAmount, aliceProof);
    }

    function test_airdrop_sweep_after_deadline() public {
        // Alice claims, Bob and Charlie do not
        vm.prank(alice);
        airdrop.claim(aliceAmount, aliceProof);

        // Warp past deadline
        vm.warp(block.timestamp + CLAIM_WINDOW + 1);

        uint256 remaining = token.balanceOf(address(airdrop));
        uint256 ownerBalBefore = token.balanceOf(deployer);

        vm.prank(deployer);
        vm.expectEmit(true, false, false, true);
        emit MerkleAirdrop.Swept(deployer, remaining);
        airdrop.sweep();

        assertEq(token.balanceOf(deployer), ownerBalBefore + remaining);
        assertEq(token.balanceOf(address(airdrop)), 0);
    }

    function test_airdrop_sweep_before_deadline_reverts() public {
        vm.prank(deployer);
        vm.expectRevert(MerkleAirdrop.DeadlineNotReached.selector);
        airdrop.sweep();
    }

    function test_airdrop_sweep_only_owner() public {
        vm.warp(block.timestamp + CLAIM_WINDOW + 1);

        vm.prank(alice);
        vm.expectRevert();
        airdrop.sweep();
    }
}
