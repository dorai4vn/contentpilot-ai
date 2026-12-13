/** CP06 §7.2 bound calculator (pure). No ledger, no provider, no network. */
import { maxOutputTokens } from "./batch";

export const MAX_INPUT_BYTES = 24_000; // deterministic truncation ceiling before bounding (proposed, not measured)

export const utf8Bytes = (s: string): number => new TextEncoder().encode(s).length;

/**
 * (b) conservative bound: a byte-level tokenizer never emits more tokens than input bytes, so bytes + OVERHEAD bounds the input.
 * `overhead` (per-message/special tokens) MUST come from provider documentation [U]; there is deliberately NO default, and a
 * heuristic multiplier (e.g. 1.25 × estimate) is not a bound and is not offered.
 */
export function reservationBound(serializedRequest: string, channelsInBatch: number, overhead: number): { inBound: number; outCap: number; reserved: number } {
  if (!Number.isInteger(overhead) || overhead < 0) throw new Error("overhead_required");
  const bytes = utf8Bytes(serializedRequest);
  if (bytes > MAX_INPUT_BYTES) throw new Error("input_too_large");
  const outCap = maxOutputTokens(channelsInBatch);
  return { inBound: bytes + overhead, outCap, reserved: bytes + overhead + outCap };
}

/** D-8: no default real budget. Unset ⇒ generation refuses. */
export const checkBudgetConfigured = (limitTokens: number | null | undefined): "ok" | "budget_unconfigured" =>
  typeof limitTokens === "number" && Number.isFinite(limitTokens) && limitTokens > 0 ? "ok" : "budget_unconfigured";
