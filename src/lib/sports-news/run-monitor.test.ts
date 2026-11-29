import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { createRunObserver, noopObserver } from "./run-monitor";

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
});
