import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";

import type { Database } from "@/types/database";

/**
 * FN12 run observer. Records what the worker ACTUALLY does (stages, per-feed fetches, counters, terminal outcome).
 * Strictly best-effort and separate from the scan gate: every call swallows its own failure, never throws, never changes
 * quota / retry / mode behaviour, and writes only allow-listed integers and fixed codes (no raw errors, URLs or payloads).
 * Counters that were not measured are simply not sent (unknown), never defaulted to 0.
 */
export type RunKind = "scan" | "tick_delivery" | "delivery_only";
export type RunStage = "started" | "collect" | "filter" | "assess" | "draft" | "publish" | "deliver" | "done";
export type RunOutcome = "completed" | "partial" | "failed" | "stopped";
export type Counters = Partial<Record<string, number>>;

export type RunObserver = {
  stage(stage: RunStage, counters?: Counters): Promise<void>;
  counters(counters: Counters): Promise<void>;
  event(stage: RunStage, code: string, data?: Counters): Promise<void>;
  feed(progress: { index: number; ok: boolean; durationMs: number; accepted: number }): void;
  finish(outcome: RunOutcome, reason?: string, counters?: Counters): Promise<void>;
  /** Awaits feed writes still in flight (feeds settle in parallel). */
  flush(): Promise<void>;
};

const quiet = async () => undefined;
export const noopObserver: RunObserver = { stage: quiet, counters: quiet, event: quiet, feed: () => undefined, finish: quiet, flush: quiet };

export async function createRunObserver(
  client: SupabaseClient<Database>, scope: { workspaceId: string; projectId: string }, kind: RunKind, isRetry = false,
): Promise<RunObserver> {
  let runId: string;
  try {
    const started = await client.rpc("start_sports_run", { p_workspace_id: scope.workspaceId, p_project_id: scope.projectId, p_kind: kind, p_is_retry: isRetry });
    if (started.error || !started.data) return noopObserver;
    runId = started.data;
  } catch { return noopObserver; }
  const base = { p_workspace_id: scope.workspaceId, p_project_id: scope.projectId, p_run_id: runId };
  const pending = new Set<Promise<unknown>>();
  const safe = (work: PromiseLike<unknown>) => {
    const tracked = Promise.resolve(work).then(() => undefined, () => undefined);
    pending.add(tracked);
    void tracked.finally(() => pending.delete(tracked));
    return tracked;
  };
  const update = (stage: RunStage | null, counters: Counters | undefined, outcome: RunOutcome | null, reason: string | null) =>
    safe(client.rpc("update_sports_run", { ...base, p_stage: stage, p_counters: counters ?? {}, p_outcome: outcome, p_reason: reason }));
  return {
    stage: (stage, counters) => update(stage, counters, null, null),
    counters: (counters) => update(null, counters, null, null),
    event: (stage, code, data) => safe(client.rpc("record_sports_run_event", { ...base, p_stage: stage, p_code: code, p_data: data ?? {} })),
    feed: ({ index, ok, durationMs, accepted }) => {
      void safe(client.rpc("record_sports_run_feed", { ...base, p_feed_index: index, p_state: ok ? "ok" : "failed", p_duration_ms: Math.round(durationMs), p_accepted: ok ? accepted : null }));
    },
    finish: async (outcome, reason, counters) => {
      await Promise.all([...pending]);
      await update(outcome === "completed" || outcome === "partial" ? "done" : null, counters, outcome, reason ?? null);
    },
    flush: async () => { await Promise.all([...pending]); },
  };
}
