import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import nextConfig from "../../../next.config";
import { runSigLipSmoke, smokeGate, syntheticJpeg } from "./runtime-smoke";

const good = { FN11_SMOKE_ENABLE: "1", VERCEL_ENV: "preview", FN11_SMOKE_TOKEN: "0123456789abcdef-token" };
const auth = `Bearer ${good.FN11_SMOKE_TOKEN}`;

describe("smoke gate (offline)", () => {
  it("is default-disabled", () => expect(smokeGate({ VERCEL_ENV: "preview" }, auth)).toMatchObject({ ok: false, status: 404 }));
  it("rejects production, development and unset VERCEL_ENV", () => {
    for (const v of ["production", "development", undefined]) expect(smokeGate({ ...good, VERCEL_ENV: v }, auth)).toMatchObject({ ok: false, status: 403, error: "preview_only" });
  });
  it("refuses to run when production-linked env names exist", () => {
    for (const name of ["NEXT_PUBLIC_SUPABASE_URL", "SUPABASE_SERVICE_ROLE_KEY", "OPENAI_API_KEY", "TELEGRAM_BOT_TOKEN", "CRON_SECRET", "DATABASE_URL"])
      expect(smokeGate({ ...good, [name]: "x" }, auth)).toMatchObject({ ok: false, error: "env_not_isolated" });
  });
  it("requires a configured token and a matching bearer", () => {
    expect(smokeGate({ ...good, FN11_SMOKE_TOKEN: "short" }, auth)).toMatchObject({ ok: false, error: "token_not_configured" });
    expect(smokeGate(good, null)).toMatchObject({ ok: false, status: 401 });
    expect(smokeGate(good, "Bearer wrong")).toMatchObject({ ok: false, status: 401 });
    expect(smokeGate(good, auth)).toEqual({ ok: true });
  });
});

describe("smoke runner (MOCK scorer: proves report shape only, not the real model)", () => {
  it("builds a deterministic synthetic JPEG", async () => {
    const a = await syntheticJpeg();
    expect(a.subarray(0, 2).toString("hex")).toBe("ffd8");
    expect((await syntheticJpeg()).equals(a)).toBe(true);
  });
  it("reports cold then warm instance, finite scores and a fail-closed verdict", async () => {
    const scorer = vi.fn(async () => ({ football: 0.001, negative: 0.5, topNegative: "x" }));
    const first = await runSigLipSmoke({ scorer, cacheDir: "/nonexistent-smoke-cache" });
    const second = await runSigLipSmoke({ scorer, cacheDir: "/nonexistent-smoke-cache" });
    expect(first).toMatchObject({ synthetic: true, status: "RUNTIME_OK", instance: { warmInstance: false, modelLoadedBeforeRequest: false }, qc: { ok: false, decision: "reject" } });
    expect(second).toMatchObject({ instance: { warmInstance: true, modelLoadedBeforeRequest: true } });
    expect((first.scores as { finite: boolean }).finite).toBe(true);
    expect(JSON.stringify(first)).not.toMatch(/process\.env|SECRET|TOKEN/);
  });
  it("reports native load errors as RUNTIME_FAILED with allowlisted fields only", async () => {
    const scorer = async () => { throw Object.assign(new Error("dlopen libonnxruntime.so failed"), { code: "ERR_DLOPEN_FAILED" }); };
    const out = await runSigLipSmoke({ scorer, cacheDir: "/nonexistent-smoke-cache" });
    expect(out.status).toBe("RUNTIME_FAILED");
    expect(out.error).toMatchObject({ code: "ERR_DLOPEN_FAILED" });
    expect((out.qc as { ok: boolean }).ok).toBe(false);
  });
});

describe("tracing includes", () => {
  it("smoke route gets the same linux native libs as the worker route", () => {
    const inc = nextConfig.outputFileTracingIncludes ?? {};
    expect(inc["/api/smoke/siglip"]).toEqual(inc["/api/cron/sports-news"]);
    expect(inc["/api/smoke/siglip"]?.[0]).toContain("onnxruntime-node/bin/napi-v3/linux/x64");
  });
});
