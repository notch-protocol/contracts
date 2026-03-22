import {
  createPublicClient,
  http,
  keccak256,
  encodeAbiParameters,
  parseAbiParameters,
  type PublicClient,
  type WalletClient,
  type Address,
  type Hex,
  type Chain,
  type Transport,
} from "viem";
import { PredictionEngineAbi, NotchScoreAbi, NotchPassMarketAbi } from "./abis.js";
import type {
  NotchConfig,
  NotchAddresses,
  PredictionInput,
  PredictorStats,
  NotchScoreBreakdown,
  Direction,
} from "./types.js";

export class NotchClient {
  public readonly addresses: NotchAddresses;
  public readonly publicClient: PublicClient;

  constructor(config: NotchConfig, publicClient?: PublicClient) {
    this.addresses = config.addresses;
    this.publicClient =
      publicClient ??
      createPublicClient({
        transport: http(config.rpcUrl),
      });
  }

  // ─── Prediction Helpers ──────────────────────────────────────────

  /** Compute the keccak256 asset hash for a trading pair */
  static assetHash(pair: string): Hex {
    return keccak256(new TextEncoder().encode(pair) as unknown as Hex);
  }

  /** Generate a cryptographic salt */
  static generateSalt(): Hex {
    const bytes = new Uint8Array(32);
    crypto.getRandomValues(bytes);
    return `0x${Array.from(bytes)
      .map((b) => b.toString(16).padStart(2, "0"))
      .join("")}` as Hex;
  }

  /** Compute commitment hash: keccak256(abi.encode(Prediction, salt)) */
  static computeCommitHash(
    predictor: Address,
    input: PredictionInput,
    salt: Hex
  ): Hex {
    const assetHash = NotchClient.assetHash(input.asset);
    const direction = input.direction === "ABOVE" ? 1 : 0;

    const encoded = encodeAbiParameters(
      parseAbiParameters(
        "address, bytes32, uint8, uint256, uint256, uint8, bytes32"
      ),
      [
        predictor,
        assetHash,
        direction,
        input.targetPrice,
        input.resolveTime,
        input.confidence,
        salt,
      ]
    );
    return keccak256(encoded);
  }

  /** Build the on-chain Prediction struct for reveal */
  static buildPredictionStruct(predictor: Address, input: PredictionInput) {
    return {
      predictor,
      asset: NotchClient.assetHash(input.asset),
      direction: input.direction === "ABOVE" ? 1 : 0,
      targetPrice: input.targetPrice,
      resolveTime: input.resolveTime,
      confidence: input.confidence,
    };
  }

  // ─── Read: Predictions ───────────────────────────────────────────

  async getPrediction(id: bigint) {
    const result = await this.publicClient.readContract({
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "predictions",
      args: [id],
    });
    return result;
  }

  async getPredictorHistory(predictor: Address): Promise<readonly bigint[]> {
    return this.publicClient.readContract({
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "getPredictorHistory",
      args: [predictor],
    });
  }

  async getNextPredictionId(): Promise<bigint> {
    return this.publicClient.readContract({
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "nextPredictionId",
    });
  }

  // ─── Read: Scores ────────────────────────────────────────────────

  async getScore(predictor: Address): Promise<bigint> {
    return this.publicClient.readContract({
      address: this.addresses.notchScore,
      abi: NotchScoreAbi,
      functionName: "getScore",
      args: [predictor],
    });
  }

  async getScoreBreakdown(predictor: Address): Promise<NotchScoreBreakdown> {
    const result = await this.publicClient.readContract({
      address: this.addresses.notchScore,
      abi: NotchScoreAbi,
      functionName: "getScoreBreakdown",
      args: [predictor],
    });
    return {
      accuracy: BigInt(result.accuracy),
      calibration: BigInt(result.calibration),
      consistency: BigInt(result.consistency),
      volume: BigInt(result.volume),
    };
  }

  async getPredictorStats(predictor: Address): Promise<PredictorStats> {
    const [composite, breakdown, totalResolved, rawAccuracy, brierScore] =
      await Promise.all([
        this.getScore(predictor),
        this.getScoreBreakdown(predictor),
        this.publicClient.readContract({
          address: this.addresses.notchScore,
          abi: NotchScoreAbi,
          functionName: "getPredictionCount",
          args: [predictor],
        }),
        this.publicClient.readContract({
          address: this.addresses.notchScore,
          abi: NotchScoreAbi,
          functionName: "getRawAccuracy",
          args: [predictor],
        }),
        this.publicClient.readContract({
          address: this.addresses.notchScore,
          abi: NotchScoreAbi,
          functionName: "getBrierScore",
          args: [predictor],
        }),
      ]);

    const totalCorrect = await this.publicClient.readContract({
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "predictorCorrectCount",
      args: [predictor],
    });

    return {
      composite,
      breakdown,
      totalResolved,
      totalCorrect,
      rawAccuracy,
      brierScore,
    };
  }

  // ─── Read: Passes ────────────────────────────────────────────────

  async getPass(passId: bigint) {
    return this.publicClient.readContract({
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "passes",
      args: [passId],
    });
  }

  async getListing(listingId: bigint) {
    return this.publicClient.readContract({
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "listings",
      args: [listingId],
    });
  }

  async getPassBalance(account: Address, passId: bigint): Promise<bigint> {
    return this.publicClient.readContract({
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "balanceOf",
      args: [account, passId],
    });
  }

  async getRemainingRedemptions(passId: bigint): Promise<bigint> {
    return this.publicClient.readContract({
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "getRemainingRedemptions",
      args: [passId],
    });
  }

  // ─── Write Helpers (return tx args for walletClient.writeContract) ─

  commitTx(commitHash: Hex) {
    return {
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "commit" as const,
      args: [commitHash] as const,
    };
  }

  revealTx(
    predictionId: bigint,
    predictor: Address,
    input: PredictionInput,
    salt: Hex
  ) {
    return {
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "reveal" as const,
      args: [
        predictionId,
        NotchClient.buildPredictionStruct(predictor, input),
        salt,
      ] as const,
    };
  }

  resolveTx(predictionId: bigint) {
    return {
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "resolve" as const,
      args: [predictionId] as const,
    };
  }

  batchResolveTx(ids: bigint[]) {
    return {
      address: this.addresses.predictionEngine,
      abi: PredictionEngineAbi,
      functionName: "batchResolve" as const,
      args: [ids] as const,
    };
  }

  createPassTx(numPredictions: bigint, price: bigint) {
    return {
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "createPass" as const,
      args: [numPredictions, price] as const,
    };
  }

  buyPassTx(passId: bigint, price: bigint) {
    return {
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "buyPass" as const,
      args: [passId] as const,
      value: price,
    };
  }

  listPassTx(passId: bigint, price: bigint) {
    return {
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "listPass" as const,
      args: [passId, price] as const,
    };
  }

  fillOrderTx(listingId: bigint, price: bigint) {
    return {
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "fillOrder" as const,
      args: [listingId] as const,
      value: price,
    };
  }

  redeemTx(passId: bigint, predictionId: bigint) {
    return {
      address: this.addresses.notchPassMarket,
      abi: NotchPassMarketAbi,
      functionName: "redeemPrediction" as const,
      args: [passId, predictionId] as const,
    };
  }

  // ─── Formatting Utilities ────────────────────────────────────────

  /** Convert WAD (1e18) to percentage string */
  static formatScore(wad: bigint): string {
    const pct = Number(wad * 1000n / BigInt(1e18)) / 10;
    return `${pct.toFixed(1)}%`;
  }

  /** Convert 18-decimal price to USD string */
  static formatPrice(wad: bigint): string {
    const num = Number(wad) / 1e18;
    return `$${num.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
  }
}
