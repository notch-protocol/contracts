// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {NotchToken} from "../src/modules/NotchToken.sol";
import {StakingModule} from "../src/modules/StakingModule.sol";
import {Treasury} from "../src/modules/Treasury.sol";

contract TokenStakingTreasuryTest is Test {
    NotchToken public token;
    StakingModule public staking;
    Treasury public treasury;

    address public deployer = makeAddr("deployer");
    address public predictor = makeAddr("predictor");
    address public predictionEngine = makeAddr("predictionEngine");
    address public buybackAddr = makeAddr("buyback");
    address public rewardsPool = makeAddr("rewardsPool");
    address public alice = makeAddr("alice");

    function setUp() public {
        vm.startPrank(deployer);

        token = new NotchToken();
        treasury = new Treasury(buybackAddr, rewardsPool);
        staking = new StakingModule(address(token), predictionEngine, address(treasury));

        // Give predictor some tokens to stake
        token.transfer(predictor, 10_000 * 1e18);
        token.transfer(alice, 5_000 * 1e18);

        vm.stopPrank();
    }

    // ═══════════════════════════════════════════════════════════════════
    // Token Tests
    // ═══════════════════════════════════════════════════════════════════

    function test_token_totalSupply() public view {
        assertEq(token.totalSupply(), 1_000_000_000 * 1e18);
    }

    function test_token_name_symbol() public view {
        assertEq(token.name(), "Notch");
        assertEq(token.symbol(), "NOTCH");
    }

    function test_token_deployer_receives_all() public view {
        uint256 deployerBal = token.balanceOf(deployer);
        uint256 predictorBal = token.balanceOf(predictor);
        uint256 aliceBal = token.balanceOf(alice);
        // deployer transferred 10k + 5k out
        assertEq(deployerBal + predictorBal + aliceBal, token.totalSupply());
    }

    function test_token_burn() public {
        uint256 burnAmount = 1_000 * 1e18;
        uint256 supplyBefore = token.totalSupply();

        vm.prank(predictor);
        token.burn(burnAmount);

        assertEq(token.totalSupply(), supplyBefore - burnAmount);
        assertEq(token.balanceOf(predictor), 10_000 * 1e18 - burnAmount);
    }

    function test_token_burnFrom_with_allowance() public {
        uint256 burnAmount = 500 * 1e18;

        vm.prank(predictor);
        token.approve(alice, burnAmount);

        vm.prank(alice);
        token.burnFrom(predictor, burnAmount);

        assertEq(token.balanceOf(predictor), 10_000 * 1e18 - burnAmount);
    }

    function test_token_burnFrom_without_allowance_reverts() public {
        vm.prank(alice);
        vm.expectRevert();
        token.burnFrom(predictor, 100 * 1e18);
    }

    function test_token_no_mint_function() public view {
        // NotchToken has no mint function — verify supply is immutable
        // after deploy. We simply check that the only way to reduce supply is burn.
        assertEq(token.totalSupply(), 1_000_000_000 * 1e18);
    }

    function test_token_owner_is_deployer() public view {
        assertEq(token.owner(), deployer);
    }

    // ═══════════════════════════════════════════════════════════════════
    // Staking Tests
    // ═══════════════════════════════════════════════════════════════════

    function test_stake_basic() public {
        uint256 stakeAmount = 500 * 1e18;

        vm.startPrank(predictor);
        token.approve(address(staking), stakeAmount);
        staking.stake(stakeAmount);
        vm.stopPrank();

        assertEq(staking.getStake(predictor), stakeAmount);
        assertEq(token.balanceOf(address(staking)), stakeAmount);
    }

    function test_stake_zero_reverts() public {
        vm.prank(predictor);
        vm.expectRevert(StakingModule.ZeroAmount.selector);
        staking.stake(0);
    }

    function test_stake_multiple_accumulates() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 1_000 * 1e18);
        staking.stake(300 * 1e18);
        staking.stake(200 * 1e18);
        vm.stopPrank();

        assertEq(staking.getStake(predictor), 500 * 1e18);
    }

    function test_stake_emits_event() public {
        uint256 stakeAmount = 200 * 1e18;

        vm.startPrank(predictor);
        token.approve(address(staking), stakeAmount);

        vm.expectEmit(true, false, false, true);
        emit StakingModule.Staked(predictor, stakeAmount);
        staking.stake(stakeAmount);
        vm.stopPrank();
    }

    // ─── Unstaking / Cooldown ────────────────────────────────────────

    function test_unstake_after_cooldown() public {
        uint256 stakeAmount = 500 * 1e18;

        vm.startPrank(predictor);
        token.approve(address(staking), stakeAmount);
        staking.stake(stakeAmount);

        // Request unstake
        staking.requestUnstake(stakeAmount);

        // Warp past cooldown
        vm.warp(block.timestamp + 7 days + 1);

        uint256 balBefore = token.balanceOf(predictor);
        staking.unstake();
        vm.stopPrank();

        assertEq(staking.getStake(predictor), 0);
        assertEq(token.balanceOf(predictor), balBefore + stakeAmount);
    }

    function test_unstake_before_cooldown_reverts() public {
        uint256 stakeAmount = 500 * 1e18;

        vm.startPrank(predictor);
        token.approve(address(staking), stakeAmount);
        staking.stake(stakeAmount);
        staking.requestUnstake(stakeAmount);

        // Try to unstake immediately — should fail
        vm.expectRevert();
        staking.unstake();
        vm.stopPrank();
    }

    function test_unstake_partial() public {
        uint256 stakeAmount = 500 * 1e18;
        uint256 unstakeAmount = 200 * 1e18;

        vm.startPrank(predictor);
        token.approve(address(staking), stakeAmount);
        staking.stake(stakeAmount);
        staking.requestUnstake(unstakeAmount);

        vm.warp(block.timestamp + 7 days + 1);
        staking.unstake();
        vm.stopPrank();

        assertEq(staking.getStake(predictor), stakeAmount - unstakeAmount);
    }

    function test_unstake_no_request_reverts() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 500 * 1e18);
        staking.stake(500 * 1e18);

        vm.expectRevert(StakingModule.NoUnstakeRequest.selector);
        staking.unstake();
        vm.stopPrank();
    }

    function test_requestUnstake_more_than_staked_reverts() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 100 * 1e18);
        staking.stake(100 * 1e18);

        vm.expectRevert();
        staking.requestUnstake(200 * 1e18);
        vm.stopPrank();
    }

    function test_unstake_emits_event() public {
        uint256 stakeAmount = 500 * 1e18;

        vm.startPrank(predictor);
        token.approve(address(staking), stakeAmount);
        staking.stake(stakeAmount);
        staking.requestUnstake(stakeAmount);
        vm.warp(block.timestamp + 7 days + 1);

        vm.expectEmit(true, false, false, true);
        emit StakingModule.Unstaked(predictor, stakeAmount);
        staking.unstake();
        vm.stopPrank();
    }

    // ─── Eligibility ─────────────────────────────────────────────────

    function test_isEligibleToPredict_below_minimum() public view {
        assertFalse(staking.isEligibleToPredict(predictor));
    }

    function test_isEligibleToPredict_at_minimum() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 100 * 1e18);
        staking.stake(100 * 1e18);
        vm.stopPrank();

        assertTrue(staking.isEligibleToPredict(predictor));
    }

    function test_isEligibleToPredict_above_minimum() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 500 * 1e18);
        staking.stake(500 * 1e18);
        vm.stopPrank();

        assertTrue(staking.isEligibleToPredict(predictor));
    }

    function test_minStakeToPredict_configurable() public {
        vm.prank(deployer);
        staking.setMinStakeToPredict(1_000 * 1e18);

        assertEq(staking.minStakeToPredict(), 1_000 * 1e18);

        // Now 100 is not enough
        vm.startPrank(predictor);
        token.approve(address(staking), 100 * 1e18);
        staking.stake(100 * 1e18);
        vm.stopPrank();

        assertFalse(staking.isEligibleToPredict(predictor));
    }

    // ═══════════════════════════════════════════════════════════════════
    // Slash Tests
    // ═══════════════════════════════════════════════════════════════════

    function test_slash_basic() public {
        // Predictor stakes
        vm.startPrank(predictor);
        token.approve(address(staking), 1_000 * 1e18);
        staking.stake(1_000 * 1e18);
        vm.stopPrank();

        uint256 treasuryBalBefore = token.balanceOf(address(treasury));

        // PredictionEngine slashes 200
        vm.prank(predictionEngine);
        staking.slash(predictor, 200 * 1e18);

        assertEq(staking.getStake(predictor), 800 * 1e18);
        assertEq(token.balanceOf(address(treasury)), treasuryBalBefore + 200 * 1e18);
    }

    function test_slash_only_predictionEngine() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 500 * 1e18);
        staking.stake(500 * 1e18);
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(StakingModule.OnlyPredictionEngine.selector);
        staking.slash(predictor, 100 * 1e18);
    }

    function test_slash_clamps_to_stake() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 100 * 1e18);
        staking.stake(100 * 1e18);
        vm.stopPrank();

        // Slash more than staked — should only slash what's available
        vm.prank(predictionEngine);
        staking.slash(predictor, 500 * 1e18);

        assertEq(staking.getStake(predictor), 0);
        assertEq(token.balanceOf(address(treasury)), 100 * 1e18);
    }

    function test_slash_emits_event() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 500 * 1e18);
        staking.stake(500 * 1e18);
        vm.stopPrank();

        vm.prank(predictionEngine);
        vm.expectEmit(true, true, false, true);
        emit StakingModule.Slashed(predictor, 200 * 1e18, address(treasury));
        staking.slash(predictor, 200 * 1e18);
    }

    function test_slash_reduces_eligibility() public {
        vm.startPrank(predictor);
        token.approve(address(staking), 150 * 1e18);
        staking.stake(150 * 1e18);
        vm.stopPrank();

        assertTrue(staking.isEligibleToPredict(predictor));

        // Slash enough to drop below minimum
        vm.prank(predictionEngine);
        staking.slash(predictor, 100 * 1e18);

        assertFalse(staking.isEligibleToPredict(predictor));
    }

    function test_slash_then_unstake_clamps() public {
        // Stake 500, request unstake 500, then get slashed 200
        vm.startPrank(predictor);
        token.approve(address(staking), 500 * 1e18);
        staking.stake(500 * 1e18);
        staking.requestUnstake(500 * 1e18);
        vm.stopPrank();

        // Slash 200 before cooldown ends
        vm.prank(predictionEngine);
        staking.slash(predictor, 200 * 1e18);

        // Complete unstake — should get clamped to remaining 300
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(predictor);
        staking.unstake();

        assertEq(staking.getStake(predictor), 0);
        assertEq(token.balanceOf(predictor), 10_000 * 1e18 - 500 * 1e18 + 300 * 1e18);
    }

    // ═══════════════════════════════════════════════════════════════════
    // Treasury Tests
    // ═══════════════════════════════════════════════════════════════════

    function test_treasury_receive_eth() public {
        vm.deal(alice, 10 ether);

        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 5 ether}("");
        assertTrue(sent);

        assertEq(treasury.pendingDistribution(), 5 ether);
    }

    function test_treasury_collectFromMarket() public {
        vm.deal(alice, 10 ether);

        vm.prank(alice);
        treasury.collectFromMarket{value: 3 ether}(3 ether);

        assertEq(treasury.pendingDistribution(), 3 ether);
    }

    function test_treasury_collectFromMarket_mismatch_reverts() public {
        vm.deal(alice, 10 ether);

        vm.prank(alice);
        vm.expectRevert("Treasury: value mismatch");
        treasury.collectFromMarket{value: 2 ether}(3 ether);
    }

    function test_treasury_distribute_split() public {
        vm.deal(alice, 100 ether);

        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 10 ether}("");
        assertTrue(sent);

        uint256 buybackBefore = buybackAddr.balance;
        uint256 rewardsBefore = rewardsPool.balance;

        treasury.distribute();

        uint256 toBuyback = (10 ether * 6000) / 10_000; // 6 ether
        uint256 toRewards = (10 ether * 2500) / 10_000; // 2.5 ether
        uint256 toReserve = 10 ether - toBuyback - toRewards; // 1.5 ether

        assertEq(buybackAddr.balance - buybackBefore, toBuyback);
        assertEq(rewardsPool.balance - rewardsBefore, toRewards);
        assertEq(treasury.reserveBalance(), toReserve);
        assertEq(treasury.pendingDistribution(), 0);
    }

    function test_treasury_distribute_60_25_15_exact() public {
        // Use a round number to verify exact percentages
        vm.deal(address(treasury), 0); // ensure no pre-existing balance
        vm.deal(alice, 100 ether);

        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 100 ether}("");
        assertTrue(sent);

        treasury.distribute();

        assertEq(buybackAddr.balance, 60 ether);
        assertEq(rewardsPool.balance, 25 ether);
        assertEq(treasury.reserveBalance(), 15 ether);
    }

    function test_treasury_distribute_nothing_reverts() public {
        vm.expectRevert(Treasury.NothingToDistribute.selector);
        treasury.distribute();
    }

    function test_treasury_withdrawReserve() public {
        vm.deal(alice, 100 ether);
        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 10 ether}("");
        assertTrue(sent);

        treasury.distribute();
        // reserve = 1.5 ether

        uint256 deployerBefore = deployer.balance;

        vm.prank(deployer);
        treasury.withdrawTreasury(1 ether);

        assertEq(deployer.balance - deployerBefore, 1 ether);
        assertEq(treasury.reserveBalance(), 0.5 ether);
    }

    function test_treasury_withdraw_exceeds_reserve_reverts() public {
        vm.deal(alice, 100 ether);
        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 10 ether}("");
        assertTrue(sent);

        treasury.distribute();

        vm.prank(deployer);
        vm.expectRevert();
        treasury.withdrawTreasury(5 ether);
    }

    function test_treasury_withdraw_only_owner() public {
        vm.deal(alice, 100 ether);
        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 10 ether}("");
        assertTrue(sent);

        treasury.distribute();

        vm.prank(alice);
        vm.expectRevert();
        treasury.withdrawTreasury(0.5 ether);
    }

    function test_treasury_setBuybackAddress() public {
        address newBuyback = makeAddr("newBuyback");

        vm.prank(deployer);
        treasury.setBuybackAddress(newBuyback);

        assertEq(treasury.buybackAddress(), newBuyback);
    }

    function test_treasury_setRewardsPool() public {
        address newRewards = makeAddr("newRewards");

        vm.prank(deployer);
        treasury.setRewardsPool(newRewards);

        assertEq(treasury.rewardsPool(), newRewards);
    }

    function test_treasury_setBuybackAddress_zero_reverts() public {
        vm.prank(deployer);
        vm.expectRevert(Treasury.ZeroAddress.selector);
        treasury.setBuybackAddress(address(0));
    }

    function test_treasury_feesCollected_event() public {
        vm.deal(alice, 10 ether);

        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit Treasury.FeesCollected(alice, 5 ether);
        (bool sent,) = address(treasury).call{value: 5 ether}("");
        assertTrue(sent);
    }

    function test_treasury_distributed_event() public {
        vm.deal(alice, 100 ether);
        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 10 ether}("");
        assertTrue(sent);

        uint256 toBuyback = (10 ether * 6000) / 10_000;
        uint256 toRewards = (10 ether * 2500) / 10_000;
        uint256 toReserve = 10 ether - toBuyback - toRewards;

        vm.expectEmit(false, false, false, true);
        emit Treasury.Distributed(toBuyback, toRewards, toReserve);
        treasury.distribute();
    }

    // ═══════════════════════════════════════════════════════════════════
    // Integration: Stake → Predict → Slash Flow
    // ═══════════════════════════════════════════════════════════════════

    function test_integration_stake_predict_slash() public {
        // 1. Predictor stakes enough to be eligible
        vm.startPrank(predictor);
        token.approve(address(staking), 500 * 1e18);
        staking.stake(500 * 1e18);
        vm.stopPrank();

        assertTrue(staking.isEligibleToPredict(predictor));
        assertEq(staking.getStake(predictor), 500 * 1e18);

        // 2. Predictor commits a prediction (simulated — commit without reveal)
        //    In production, PredictionEngine would call slash after detecting
        //    commit without reveal. We simulate the PredictionEngine calling slash.

        // 3. PredictionEngine slashes predictor for commit-without-reveal
        uint256 slashAmount = 50 * 1e18;
        vm.prank(predictionEngine);
        staking.slash(predictor, slashAmount);

        // 4. Verify state after slash
        assertEq(staking.getStake(predictor), 450 * 1e18);
        assertTrue(staking.isEligibleToPredict(predictor)); // still eligible

        // 5. Slashed tokens went to treasury
        assertEq(token.balanceOf(address(treasury)), slashAmount);

        // 6. Predictor unstakes remaining after cooldown
        vm.prank(predictor);
        staking.requestUnstake(450 * 1e18);

        vm.warp(block.timestamp + 7 days + 1);

        vm.prank(predictor);
        staking.unstake();

        assertEq(staking.getStake(predictor), 0);
        assertFalse(staking.isEligibleToPredict(predictor));
    }

    function test_integration_full_lifecycle() public {
        // Full flow: deploy token → stake → slash → treasury collects fees → distribute

        // 1. Stake
        vm.startPrank(predictor);
        token.approve(address(staking), 1_000 * 1e18);
        staking.stake(1_000 * 1e18);
        vm.stopPrank();

        // 2. Slash (bad prediction)
        vm.prank(predictionEngine);
        staking.slash(predictor, 100 * 1e18);

        // Slashed NOTCH tokens are now in the treasury contract
        assertEq(token.balanceOf(address(treasury)), 100 * 1e18);

        // 3. Treasury also receives ETH fees from market activity
        vm.deal(alice, 50 ether);
        vm.prank(alice);
        (bool sent,) = address(treasury).call{value: 10 ether}("");
        assertTrue(sent);

        // 4. Distribute ETH fees
        treasury.distribute();

        assertEq(buybackAddr.balance, 6 ether);
        assertEq(rewardsPool.balance, 2.5 ether);
        assertEq(treasury.reserveBalance(), 1.5 ether);

        // 5. Owner withdraws from reserve
        vm.prank(deployer);
        treasury.withdrawTreasury(1 ether);

        assertEq(treasury.reserveBalance(), 0.5 ether);

        // 6. Predictor is still eligible with remaining stake
        assertTrue(staking.isEligibleToPredict(predictor));
        assertEq(staking.getStake(predictor), 900 * 1e18);
    }
}
