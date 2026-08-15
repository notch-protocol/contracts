// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IOracle} from "../interfaces/IOracle.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @title PredictionEngine — Commit-reveal-resolve prediction cycle
/// @notice Core contract for Notch Protocol. Predictors commit hashed predictions,
///         reveal them after a delay, and the oracle resolves correctness.
contract PredictionEngine is ReentrancyGuard, Pausable {
    // ─── Types ───────────────────────────────────────────────────────

    enum Direction {
        BELOW,
        ABOVE
    }

    enum Status {
        COMMITTED,
        REVEALED,
        RESOLVED_CORRECT,
        RESOLVED_WRONG,
        EXPIRED,
        UNRESOLVABLE
    }

    struct Prediction {
        address predictor;
        bytes32 asset;       // keccak256("ETH/USD")
        Direction direction;
        uint256 targetPrice; // 18-decimal fixed point
        uint256 resolveTime; // unix timestamp
        uint8 confidence;    // 1-99
    }

    struct PredictionRecord {
        bytes32 commitHash;
        address predictor;
        uint48 commitTime;
        uint48 revealTime;
        uint48 resolveTime;
        Status status;
        // Populated after reveal
        bytes32 asset;
        Direction direction;
        uint256 targetPrice;
        uint8 confidence;
        // Populated after resolution
        uint256 resolvedPrice;
        bool correct;
    }

    // ─── State ───────────────────────────────────────────────────────

    IOracle public oracle;
    address public owner;
    address public scoreRegistry;
    address public stakingModule;
    address public assetScoreTracker;

    uint256 public nextPredictionId;
    uint256 public minRevealDelay = 5 minutes;
    uint256 public maxResolutionDelay = 7 days;
    uint256 public resolveBounty = 0.0001 ether;

    mapping(uint256 => PredictionRecord) public predictions;
    mapping(bytes32 => uint256) public commitHashToId;

    // Per-predictor tracking
    mapping(address => uint256[]) public predictorHistory;
    mapping(address => uint256) public predictorResolvedCount;
    mapping(address => uint256) public predictorCorrectCount;

    // ─── Events ──────────────────────────────────────────────────────

    event PredictionCommitted(uint256 indexed id, address indexed predictor, bytes32 commitHash, uint256 commitTime);
    event PredictionRevealed(
        uint256 indexed id,
        address indexed predictor,
        bytes32 indexed asset,
        Direction direction,
        uint256 targetPrice,
        uint256 resolveTime,
        uint8 confidence
    );
    event PredictionResolved(
        uint256 indexed id,
        address indexed predictor,
        bool correct,
        uint256 resolvedPrice,
        uint256 targetPrice
    );
    event PredictionExpired(uint256 indexed id);
    event PredictionUnresolvable(uint256 indexed id);
    event OracleUpdated(address indexed oldOracle, address indexed newOracle);
    event ScoreRegistryUpdated(address indexed oldRegistry, address indexed newRegistry);

    // ─── Errors ──────────────────────────────────────────────────────

    error NotOwner();
    error CommitHashAlreadyUsed();
    error PredictionNotFound();
    error InvalidStatus(Status expected, Status actual);
    error RevealTooEarly(uint256 earliest, uint256 current);
    error HashMismatch();
    error InvalidConfidence();
    error ResolveTimeInPast();
    error ResolveTooEarly(uint256 resolveTime, uint256 current);
    error ResolutionWindowExpired();
    error OraclePriceUnavailable();

    // ─── Modifiers ───────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ─── Constructor ─────────────────────────────────────────────────

    constructor(address _oracle) {
        oracle = IOracle(_oracle);
        owner = msg.sender;
    }

    // ─── Commit ──────────────────────────────────────────────────────

    /// @notice Commit a hashed prediction. The hash = keccak256(abi.encode(Prediction, salt)).
    /// @param commitHash The keccak256 commitment hash
    /// @return predictionId The assigned prediction ID
    function commit(bytes32 commitHash) external whenNotPaused returns (uint256 predictionId) {
        if (commitHashToId[commitHash] != 0) revert CommitHashAlreadyUsed();

        // Paper §2.1: predictor must have staked minimum $NOTCH
        if (stakingModule != address(0)) {
            require(IStakingCheck(stakingModule).isEligibleToPredict(msg.sender), "Must stake to predict");
        }

        predictionId = ++nextPredictionId; // starts at 1, 0 = not found

        predictions[predictionId] = PredictionRecord({
            commitHash: commitHash,
            predictor: msg.sender,
            commitTime: uint48(block.timestamp),
            revealTime: 0,
            resolveTime: 0,
            status: Status.COMMITTED,
            asset: bytes32(0),
            direction: Direction.BELOW,
            targetPrice: 0,
            confidence: 0,
            resolvedPrice: 0,
            correct: false
        });

        commitHashToId[commitHash] = predictionId;
        predictorHistory[msg.sender].push(predictionId);

        emit PredictionCommitted(predictionId, msg.sender, commitHash, block.timestamp);
    }

    // ─── Reveal ──────────────────────────────────────────────────────

    /// @notice Reveal a previously committed prediction.
    /// @param predictionId The prediction to reveal
    /// @param pred The full Prediction struct
    /// @param salt The salt used in the commitment hash
    function reveal(uint256 predictionId, Prediction calldata pred, bytes32 salt) external whenNotPaused {
        PredictionRecord storage record = predictions[predictionId];

        if (record.commitHash == bytes32(0)) revert PredictionNotFound();
        if (record.status != Status.COMMITTED) {
            revert InvalidStatus(Status.COMMITTED, record.status);
        }

        // Enforce minimum reveal delay
        uint256 earliest = record.commitTime + minRevealDelay;
        if (block.timestamp < earliest) {
            revert RevealTooEarly(earliest, block.timestamp);
        }

        // Verify the hash
        bytes32 expectedHash = keccak256(abi.encode(pred, salt));
        if (expectedHash != record.commitHash) revert HashMismatch();

        // Validate prediction fields
        if (pred.confidence == 0 || pred.confidence >= 100) revert InvalidConfidence();
        if (pred.resolveTime <= record.commitTime) revert ResolveTimeInPast();
        if (pred.predictor != record.predictor) revert HashMismatch();

        // Store revealed data
        record.asset = pred.asset;
        record.direction = pred.direction;
        record.targetPrice = pred.targetPrice;
        record.confidence = pred.confidence;
        record.resolveTime = uint48(pred.resolveTime);
        record.revealTime = uint48(block.timestamp);
        record.status = Status.REVEALED;

        emit PredictionRevealed(
            predictionId,
            pred.predictor,
            pred.asset,
            pred.direction,
            pred.targetPrice,
            pred.resolveTime,
            pred.confidence
        );
    }

    // ─── Resolve ─────────────────────────────────────────────────────

    /// @notice Resolve a prediction against the oracle. Anyone can call this.
    /// @param predictionId The prediction to resolve
    function resolve(uint256 predictionId) external nonReentrant whenNotPaused {
        _resolve(predictionId, msg.sender);
    }

    /// @notice Batch resolve multiple predictions. Gas-efficient.
    /// @param ids Array of prediction IDs to resolve
    function batchResolve(uint256[] calldata ids) external nonReentrant {
        for (uint256 i = 0; i < ids.length; i++) {
            // Skip failures — don't let one bad resolution block the batch
            try this._resolveExternal(ids[i], msg.sender) {} catch {}
        }
    }

    /// @dev External wrapper so batchResolve can use try/catch. Only callable by self.
    function _resolveExternal(uint256 predictionId, address bountyRecipient) external {
        require(msg.sender == address(this), "only self");
        _resolve(predictionId, bountyRecipient);
    }

    function _resolve(uint256 predictionId, address bountyRecipient) internal {
        PredictionRecord storage record = predictions[predictionId];

        if (record.commitHash == bytes32(0)) revert PredictionNotFound();
        if (record.status != Status.REVEALED) {
            revert InvalidStatus(Status.REVEALED, record.status);
        }
        if (block.timestamp < record.resolveTime) {
            revert ResolveTooEarly(record.resolveTime, block.timestamp);
        }

        // Check resolution window hasn't expired
        if (block.timestamp > record.resolveTime + maxResolutionDelay) {
            record.status = Status.EXPIRED;
            // Paper §2.1: non-reveal is scored as maximally incorrect (o=0)
            if (scoreRegistry != address(0)) {
                IScoreCallback(scoreRegistry).onPredictionResolved(
                    record.predictor, predictionId, false, 99
                );
            }
            predictorResolvedCount[record.predictor]++;
            emit PredictionExpired(predictionId);
            return;
        }

        // Query oracle
        (uint256 price, uint256 priceTimestamp) = oracle.getPriceAt(record.asset, record.resolveTime);

        // If oracle can't provide price, mark unresolvable
        if (price == 0 || priceTimestamp == 0) {
            record.status = Status.UNRESOLVABLE;
            emit PredictionUnresolvable(predictionId);
            return;
        }

        // Determine correctness
        bool correct;
        if (record.direction == Direction.ABOVE) {
            correct = price >= record.targetPrice;
        } else {
            correct = price < record.targetPrice;
        }

        record.resolvedPrice = price;
        record.correct = correct;
        record.status = correct ? Status.RESOLVED_CORRECT : Status.RESOLVED_WRONG;

        // Update predictor stats
        predictorResolvedCount[record.predictor]++;
        if (correct) {
            predictorCorrectCount[record.predictor]++;
        }

        // Notify score registry if set
        if (scoreRegistry != address(0)) {
            IScoreCallback(scoreRegistry).onPredictionResolved(
                record.predictor, predictionId, correct, record.confidence
            );
        }

        // Notify asset score tracker if set
        if (assetScoreTracker != address(0)) {
            IAssetScoreCallback(assetScoreTracker).onPredictionResolved(
                record.predictor, record.asset, correct, record.confidence
            );
        }

        // Pay resolve bounty
        if (resolveBounty > 0 && address(this).balance >= resolveBounty) {
            (bool sent,) = bountyRecipient.call{value: resolveBounty}("");
            sent; // silence unused variable warning
        }

        emit PredictionResolved(predictionId, record.predictor, correct, price, record.targetPrice);
    }

    // ─── Views ───────────────────────────────────────────────────────

    /// @notice Get a predictor's prediction history (IDs)
    function getPredictorHistory(address predictor) external view returns (uint256[] memory) {
        return predictorHistory[predictor];
    }

    /// @notice Get a predictor's history length
    function getPredictorHistoryLength(address predictor) external view returns (uint256) {
        return predictorHistory[predictor].length;
    }

    /// @notice Get a slice of predictor history (for pagination)
    function getPredictorHistorySlice(address predictor, uint256 offset, uint256 count)
        external
        view
        returns (uint256[] memory ids)
    {
        uint256[] storage history = predictorHistory[predictor];
        uint256 len = history.length;
        if (offset >= len) return new uint256[](0);

        uint256 end = offset + count;
        if (end > len) end = len;
        ids = new uint256[](end - offset);
        for (uint256 i = offset; i < end; i++) {
            ids[i - offset] = history[i];
        }
    }

    // ─── Admin ───────────────────────────────────────────────────────

    function setOracle(address _oracle) external onlyOwner {
        emit OracleUpdated(address(oracle), _oracle);
        oracle = IOracle(_oracle);
    }

    function setScoreRegistry(address _registry) external onlyOwner {
        emit ScoreRegistryUpdated(scoreRegistry, _registry);
        scoreRegistry = _registry;
    }

    function setStakingModule(address _module) external onlyOwner {
        stakingModule = _module;
    }

    function setAssetScoreTracker(address _tracker) external onlyOwner {
        assetScoreTracker = _tracker;
    }

    function setMinRevealDelay(uint256 _delay) external onlyOwner {
        minRevealDelay = _delay;
    }

    function setMaxResolutionDelay(uint256 _delay) external onlyOwner {
        maxResolutionDelay = _delay;
    }

    function setResolveBounty(uint256 _bounty) external onlyOwner {
        resolveBounty = _bounty;
    }

    /// @notice Pause the contract (emergency stop)
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Unpause the contract
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Fund the contract for resolve bounties
    receive() external payable {}
}

/// @notice Callback interface for score registry
interface IScoreCallback {
    function onPredictionResolved(address predictor, uint256 predictionId, bool correct, uint8 confidence) external;
}

/// @notice Callback interface for asset score tracker
interface IAssetScoreCallback {
    function onPredictionResolved(address predictor, bytes32 asset, bool correct, uint8 confidence) external;
}

/// @notice Interface for staking eligibility check
interface IStakingCheck {
    function isEligibleToPredict(address predictor) external view returns (bool);
}
