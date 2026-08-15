// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {PredictionEngine} from "../src/core/PredictionEngine.sol";
import {NotchScore} from "../src/core/NotchScore.sol";
import {NotchPassMarket} from "../src/core/NotchPassMarket.sol";
import {ChainlinkAdapter} from "../src/oracles/ChainlinkAdapter.sol";
import {PythAdapter} from "../src/oracles/PythAdapter.sol";
import {DualOracle} from "../src/oracles/DualOracle.sol";
import {IOracle} from "../src/interfaces/IOracle.sol";
import {NotchToken} from "../src/modules/NotchToken.sol";
import {StakingModule} from "../src/modules/StakingModule.sol";
import {Treasury} from "../src/modules/Treasury.sol";

/// @title Deploy — Deploy Notch Protocol to Arbitrum Sepolia
/// @notice Usage: forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
contract Deploy is Script {
    // Chainlink feed addresses on Arbitrum Sepolia
    // See: https://docs.chain.link/data-feeds/price-feeds/addresses?network=arbitrum
    address constant CHAINLINK_ETH_USD_SEPOLIA = 0xd30e2101a97dcbAeBCBC04F14C3f624E67A35165;
    address constant CHAINLINK_BTC_USD_SEPOLIA = 0x56a43EB56Da12C0dc1D972ACb089c06a5dEF8e69;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);
        address treasury = vm.envOr("TREASURY", deployer);

        console.log("Deployer:", deployer);
        console.log("Treasury:", treasury);

        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy oracle adapter
        ChainlinkAdapter oracle = new ChainlinkAdapter();
        console.log("ChainlinkAdapter:", address(oracle));

        // Register price feeds
        oracle.registerFeed("ETH/USD", CHAINLINK_ETH_USD_SEPOLIA);
        oracle.registerFeed("BTC/USD", CHAINLINK_BTC_USD_SEPOLIA);

        // 2. Deploy prediction engine
        PredictionEngine engine = new PredictionEngine(address(oracle));
        console.log("PredictionEngine:", address(engine));

        // 3. Deploy score registry (immutable, linked to engine)
        NotchScore score = new NotchScore(address(engine));
        console.log("NotchScore:", address(score));

        // 4. Wire score registry into engine
        engine.setScoreRegistry(address(score));

        // 5. Deploy pass marketplace
        NotchPassMarket market = new NotchPassMarket(treasury, address(score));
        console.log("NotchPassMarket:", address(market));

        // 6. Fund engine for resolve bounties (0.01 ETH)
        (bool sent,) = address(engine).call{value: 0.01 ether}("");
        require(sent, "Failed to fund engine");

        vm.stopBroadcast();

        // Log deployment summary
        console.log("");
        console.log("=== NOTCH PROTOCOL DEPLOYED ===");
        console.log("Oracle:     ", address(oracle));
        console.log("Engine:     ", address(engine));
        console.log("Score:      ", address(score));
        console.log("Market:     ", address(market));
        console.log("Treasury:   ", treasury);
        console.log("===============================");
    }
}

/// @title DeployMainnet — Deploy to Arbitrum One (mainnet)
contract DeployMainnet is Script {
    // Chainlink feed addresses on Arbitrum One
    address constant CHAINLINK_ETH_USD = 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612;
    address constant CHAINLINK_BTC_USD = 0x6ce185860a4963106506C203335A2910413708e9;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);
        address treasury = vm.envAddress("TREASURY");

        console.log("!!! MAINNET DEPLOYMENT !!!");
        console.log("Deployer:", deployer);
        console.log("Treasury:", treasury);

        vm.startBroadcast(deployerPrivateKey);

        ChainlinkAdapter oracle = new ChainlinkAdapter();
        oracle.registerFeed("ETH/USD", CHAINLINK_ETH_USD);
        oracle.registerFeed("BTC/USD", CHAINLINK_BTC_USD);

        PredictionEngine engine = new PredictionEngine(address(oracle));
        NotchScore score = new NotchScore(address(engine));
        engine.setScoreRegistry(address(score));

        NotchPassMarket market = new NotchPassMarket(treasury, address(score));

        vm.stopBroadcast();

        console.log("=== NOTCH PROTOCOL (MAINNET) ===");
        console.log("Oracle:     ", address(oracle));
        console.log("Engine:     ", address(engine));
        console.log("Score:      ", address(score));
        console.log("Market:     ", address(market));
        console.log("================================");
    }
}

/// @title DeployFull — Deploy ALL Notch Protocol contracts with DualOracle and modules
/// @notice Usage: forge script script/Deploy.s.sol:DeployFull --rpc-url $RPC_URL --broadcast --verify
contract DeployFull is Script {
    // Chainlink feed addresses on Arbitrum Sepolia
    address constant CHAINLINK_ETH_USD_SEPOLIA = 0xd30e2101a97dcbAeBCBC04F14C3f624E67A35165;
    address constant CHAINLINK_BTC_USD_SEPOLIA = 0x56a43EB56Da12C0dc1D972ACb089c06a5dEF8e69;

    // Pyth contract on Arbitrum Sepolia
    // See: https://docs.pyth.network/price-feeds/contract-addresses/evm
    address constant PYTH_ARBITRUM_SEPOLIA = 0x4374e5a8b9C22271E9EB878A2AA31DE97DF15DAF;

    // Pyth price feed IDs (Arbitrum)
    // See: https://pyth.network/developers/price-feed-ids
    bytes32 constant PYTH_ETH_USD_ID = 0xff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace;
    bytes32 constant PYTH_BTC_USD_ID = 0xe62df6c8b4a85fe1a67db44dc12de5db330f7ac66b72dc658afedf0f4a415b43;

    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPrivateKey);
        address buybackAddr = vm.envOr("BUYBACK_ADDRESS", deployer);
        address rewardsAddr = vm.envOr("REWARDS_POOL", deployer);

        console.log("=== FULL DEPLOYMENT ===");
        console.log("Deployer:", deployer);

        vm.startBroadcast(deployerPrivateKey);

        // ─── 1. Oracle Layer ──────────────────────────────────────────

        // 1a. Chainlink adapter (primary)
        ChainlinkAdapter chainlink = new ChainlinkAdapter();
        chainlink.registerFeed("ETH/USD", CHAINLINK_ETH_USD_SEPOLIA);
        chainlink.registerFeed("BTC/USD", CHAINLINK_BTC_USD_SEPOLIA);
        console.log("ChainlinkAdapter:", address(chainlink));

        // 1b. Pyth adapter (fallback)
        PythAdapter pythAdapter = new PythAdapter(PYTH_ARBITRUM_SEPOLIA);
        pythAdapter.registerFeed("ETH/USD", PYTH_ETH_USD_ID);
        pythAdapter.registerFeed("BTC/USD", PYTH_BTC_USD_ID);
        console.log("PythAdapter:     ", address(pythAdapter));

        // 1c. DualOracle (Chainlink primary, Pyth fallback)
        DualOracle dualOracle = new DualOracle(IOracle(address(chainlink)), IOracle(address(pythAdapter)));
        console.log("DualOracle:      ", address(dualOracle));

        // ─── 2. Core Protocol ─────────────────────────────────────────

        // 2a. PredictionEngine using DualOracle
        PredictionEngine engine = new PredictionEngine(address(dualOracle));
        console.log("PredictionEngine:", address(engine));

        // 2b. NotchScore (immutable scoring, linked to engine)
        NotchScore score = new NotchScore(address(engine));
        console.log("NotchScore:      ", address(score));

        // 2c. Wire score registry into engine
        engine.setScoreRegistry(address(score));

        // ─── 3. Modules ──────────────────────────────────────────────

        // 3a. NotchToken ($NOTCH ERC-20)
        NotchToken token = new NotchToken();
        console.log("NotchToken:      ", address(token));

        // 3b. Treasury (fee distribution)
        Treasury treasury = new Treasury(buybackAddr, rewardsAddr);
        console.log("Treasury:        ", address(treasury));

        // 3c. NotchPassMarket (uses treasury address, linked to score)
        NotchPassMarket market = new NotchPassMarket(address(treasury), address(score));
        console.log("NotchPassMarket: ", address(market));

        // 3d. StakingModule (stake $NOTCH to predict)
        StakingModule staking = new StakingModule(address(token), address(engine), address(treasury));
        console.log("StakingModule:   ", address(staking));

        // 3e. Wire staking into engine
        engine.setStakingModule(address(staking));

        // ─── 4. Fund Engine ──────────────────────────────────────────

        (bool sent,) = address(engine).call{value: 0.01 ether}("");
        require(sent, "Failed to fund engine");

        vm.stopBroadcast();

        // ─── Summary ─────────────────────────────────────────────────

        console.log("");
        console.log("=== NOTCH PROTOCOL (FULL) DEPLOYED ===");
        console.log("Chainlink:  ", address(chainlink));
        console.log("Pyth:       ", address(pythAdapter));
        console.log("DualOracle: ", address(dualOracle));
        console.log("Engine:     ", address(engine));
        console.log("Score:      ", address(score));
        console.log("Token:      ", address(token));
        console.log("Treasury:   ", address(treasury));
        console.log("Market:     ", address(market));
        console.log("Staking:    ", address(staking));
        console.log("=======================================");
    }
}
