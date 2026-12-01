import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { OBSERVER_CALL_TIMEOUT_MS, createRunObserver, noopObserver } from "./run-monitor";

const scope = { workspaceId: "w", projectId: "p" };

describe("FN12 run observer is best-effort", () => {
  it("falls back to a no-op when the start RPC fails or throws, never throwing", async () => {
    const failing = { rpc: vi.fn().mockResolvedValue({ data: null, error: { message: "boom" } }) };
    expect(await createRunObserver(failing as never, scope, "scan")).toBe(noopObserver);
    const throwing = { rpc: vi.fn().mockRejectedValue(new Error("down")) };
    expect(await createRunObserver(throwing as never, scope, "scan")).toBe(noopObserver);
  });
  it("swallows write failures after start and sends only measured counters", async () => {
    const rpc = vi.fn(async (name: string) => name === "start_sports_run" ? { data: "run-1", error: null } : Promise.reject(new Error("db down")));
    const obs = await createRunObserver({ rpc } as never, scope, "scan", true);
    expect(rpc).toHaveBeenCalledWith("start_sports_run", expect.objectContaining({ p_kind: "scan", p_is_retry: true }));
    await expect(obs.stage("collect", { feedsTotal: 11 })).resolves.toBeUndefined();
    obs.feed({ index: 0, ok: true, durationMs: 120.4, accepted: 7 });
    obs.feed({ index: 1, ok: false, durationMs: 8000, accepted: 0 });
    await expect(obs.finish("failed", "worker_error")).resolves.toBeUndefined();
    expect(rpc).toHaveBeenCalledWith("update_sports_run", expect.objectContaining({ p_stage: "collect", p_counters: { feedsTotal: 11 } }));
    expect(rpc).toHaveBeenCalledWith("record_sports_run_feed", expect.objectContaining({ p_feed_index: 0, p_state: "ok", p_duration_ms: 120, p_accepted: 7 }));
    expect(rpc).toHaveBeenCalledWith("record_sports_run_feed", expect.objectContaining({ p_feed_index: 1, p_state: "failed", p_accepted: null }));
    // a failed run keeps its last real stage instead of claiming "done"
    expect(rpc).toHaveBeenCalledWith("update_sports_run", expect.objectContaining({ p_stage: null, p_outcome: "failed", p_reason: "worker_error" }));
  });
  it("survives synchronous RPC throws on every call type", async () => {
    const rpc = vi.fn((name: string) => { if (name === "start_sports_run") return Promise.resolve({ data: "run-1", error: null }); throw new Error("sync"); });
    const obs = await createRunObserver({ rpc } as never, scope, "scan");
    await expect(obs.stage("collect")).resolves.toBeUndefined();
    obs.feed({ index: 0, key: "abcdef12", ok: false, durationMs: 1, accepted: 0, failure: "timeout" });
    await expect(obs.event("filter", "no_articles_today")).resolves.toBeUndefined();
    await expect(obs.finish("failed", "worker_error")).resolves.toBeUndefined();
  });
  it("falls back to no-op when start throws synchronously", async () => {
    const rpc = vi.fn(() => { throw new Error("sync"); });
    expect(await createRunObserver({ rpc } as never, scope, "scan")).toBe(noopObserver);
  });
  it("bounds slow calls by a timeout and opens a circuit after repeated failures, but still tries the terminal write", async () => {
    vi.useFakeTimers();
    try {
      const rpc = vi.fn((name: string) => name === "start_sports_run" ? Promise.resolve({ data: "run-1", error: null }) : new Promise(() => undefined));
      const obs = await createRunObserver({ rpc } as never, scope, "scan");
      const started = Date.now();
      const calls = [obs.stage("collect"), obs.stage("filter"), obs.stage("assess")];
      await vi.advanceTimersByTimeAsync(OBSERVER_CALL_TIMEOUT_MS);
      await Promise.all(calls);
      expect(Date.now() - started).toBeLessThanOrEqual(OBSERVER_CALL_TIMEOUT_MS + 5);
      const before = rpc.mock.calls.length;
      await obs.stage("draft"); // circuit open: no database call
      expect(rpc.mock.calls.length).toBe(before);
      const finishing = obs.finish("failed", "worker_error");
      await vi.advanceTimersByTimeAsync(OBSERVER_CALL_TIMEOUT_MS);
      await finishing;
      expect(rpc).toHaveBeenLastCalledWith("update_sports_run", expect.objectContaining({ p_outcome: "failed" }));
    } finally { vi.useRealTimers(); }
  });
  it("sends the stable source key and a fixed failure code only", async () => {
    const rpc = vi.fn(async (name: string) => ({ data: name === "start_sports_run" ? "run-1" : null, error: null }));
    const obs = await createRunObserver({ rpc } as never, scope, "scan");
    obs.feed({ index: 2, key: "0a1b2c3d", ok: false, durationMs: 50, accepted: 0, failure: "http" });
    await obs.flush();
    expect(rpc).toHaveBeenCalledWith("record_sports_run_feed", expect.objectContaining({ p_feed_key: "0a1b2c3d", p_failure: "http", p_accepted: null }));
  });
});
