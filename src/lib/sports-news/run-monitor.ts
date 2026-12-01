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
  feed(progress: { index: number; key?: string; ok: boolean; durationMs: number; accepted: number; failure?: string }): void;
  finish(outcome: RunOutcome, reason?: string, counters?: Counters): Promise<void>;
  /** Awaits feed writes still in flight (feeds settle in parallel). */
  flush(): Promise<void>;
};

const quiet = async () => undefined;
export const noopObserver: RunObserver = { stage: quiet, counters: quiet, event: quiet, feed: () => undefined, finish: quiet, flush: quiet };

/** Every telemetry call is bounded: a slow database cannot hold the worker longer than this. */
export const OBSERVER_CALL_TIMEOUT_MS = 2000;
/** After this many consecutive failed/slow calls the observer stops calling the database for the rest of the run. */
export const OBSERVER_MAX_FAILURES = 3;

type Settled = { ok: boolean };
/** Runs one RPC thunk with synchronous-throw, rejection and timeout protection. Never throws, never exceeds the timeout. */
function bounded(thunk: () => PromiseLike<unknown>): Promise<Settled & { data?: unknown }> {
  return new Promise((resolve) => {
    const timer = setTimeout(() => resolve({ ok: false }), OBSERVER_CALL_TIMEOUT_MS);
    const done = (value: Settled & { data?: unknown }) => { clearTimeout(timer); resolve(value); };
    try {
      Promise.resolve(thunk()).then(
        (result) => { const r = result as { error?: unknown; data?: unknown } | null; done({ ok: !r?.error, data: r?.data }); },
        () => done({ ok: false }),
      );
    } catch { done({ ok: false }); }
  });
}

export async function createRunObserver(
  client: SupabaseClient<Database>, scope: { workspaceId: string; projectId: string }, kind: RunKind, isRetry = false,
): Promise<RunObserver> {
  const started = await bounded(() => client.rpc("start_sports_run", { p_workspace_id: scope.workspaceId, p_project_id: scope.projectId, p_kind: kind, p_is_retry: isRetry }));
  if (!started.ok || typeof started.data !== "string" || !started.data) return noopObserver;
  const runId = started.data;
  const base = { p_workspace_id: scope.workspaceId, p_project_id: scope.projectId, p_run_id: runId };
  const pending = new Set<Promise<unknown>>();
  let failures = 0;
  const safe = (thunk: () => PromiseLike<unknown>) => {
    if (failures >= OBSERVER_MAX_FAILURES) return Promise.resolve();
    const tracked = bounded(thunk).then((result) => { failures = result.ok ? 0 : failures + 1; });
    pending.add(tracked);
    void tracked.finally(() => pending.delete(tracked));
    return tracked;
  };
  const update = (stage: RunStage | null, counters: Counters | undefined, outcome: RunOutcome | null, reason: string | null) =>
    safe(() => client.rpc("update_sports_run", { ...base, p_stage: stage, p_counters: counters ?? {}, p_outcome: outcome, p_reason: reason }));
  return {
    stage: (stage, counters) => update(stage, counters, null, null),
    counters: (counters) => update(null, counters, null, null),
    event: (stage, code, data) => safe(() => client.rpc("record_sports_run_event", { ...base, p_stage: stage, p_code: code, p_data: data ?? {} })),
    feed: ({ index, key, ok, durationMs, accepted, failure }) => {
      void safe(() => client.rpc("record_sports_run_feed", { ...base, p_feed_index: index, p_state: ok ? "ok" : "failed", p_duration_ms: Math.round(durationMs), p_accepted: ok ? accepted : null, p_feed_key: key ?? null, p_failure: ok ? null : failure ?? null }));
    },
    finish: async (outcome, reason, counters) => {
      await Promise.all([...pending]);
      // The terminal write must be attempted even after the circuit opened, so a finished run is not left "running".
      failures = 0;
      await update(outcome === "completed" || outcome === "partial" ? "done" : null, counters, outcome, reason ?? null);
    },
    flush: async () => { await Promise.all([...pending]); },
  };
}
