import type { Hex, Address } from "viem";

// ─── Prediction Types ────────────────────────────────────────────

export type Direction = "ABOVE" | "BELOW";

export type PredictionStatus =
  | "COMMITTED"
  | "REVEALED"
  | "RESOLVED_CORRECT"
  | "RESOLVED_WRONG"
  | "EXPIRED"
  | "UNRESOLVABLE";

export interface PredictionInput {
  asset: string; // e.g., "ETH/USD"
  direction: Direction;
  targetPrice: bigint; // 18-decimal
  resolveTime: bigint; // unix timestamp
  confidence: number; // 1-99
}

export interface PredictionRecord {
  id: bigint;
  predictor: Address;
  commitHash: Hex;
  commitTime: number;
  revealTime: number | null;
  resolveTime: number | null;
  status: PredictionStatus;
  asset: Hex | null;
  direction: Direction | null;
  targetPrice: bigint | null;
  confidence: number | null;
  resolvedPrice: bigint | null;
  correct: boolean | null;
}

// ─── Score Types ─────────────────────────────────────────────────

export interface NotchScoreBreakdown {
  accuracy: bigint;
  calibration: bigint;
  consistency: bigint;
  volume: bigint;
}

export interface PredictorStats {
  composite: bigint;
  breakdown: NotchScoreBreakdown;
  totalResolved: bigint;
  totalCorrect: bigint;
  rawAccuracy: bigint;
  brierScore: bigint;
}

// ─── Pass Types ──────────────────────────────────────────────────

export interface NotchPass {
  id: bigint;
  predictor: Address;
  totalPredictions: number;
  redeemed: number;
  price: bigint;
  createdAt: number;
  active: boolean;
}

export interface PassListing {
  id: bigint;
  passId: bigint;
  seller: Address;
  price: bigint;
  active: boolean;
}

// ─── Config ──────────────────────────────────────────────────────

export interface NotchAddresses {
  predictionEngine: Address;
  notchScore: Address;
  notchPassMarket: Address;
}

export interface NotchConfig {
  addresses: NotchAddresses;
  chainId: number;
  rpcUrl?: string;
}
