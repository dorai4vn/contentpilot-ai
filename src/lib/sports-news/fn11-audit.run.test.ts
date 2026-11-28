import { execFileSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

/**
 * OPT-IN real FN11-D audit (skipped in `npm run check`). Runs ONLY in the reviewed isolated audit job, never in the
 * Claude agent run. Needs FN11_D_AUDIT_OUT (artifact dir) + OPENAI_API_KEY/OPENAI_MODEL. Reads live public RSS and article
 * pages (read-only), calls the provider at most 20 times, writes only the sanitized JSON report. No DB / Telegram.
 * Missing credentials => BLOCKED report + failing exit (fail closed, nothing mocked).
 */
const out = process.env.FN11_D_AUDIT_OUT;
describe.skipIf(!out)("FN11-D real-output audit (isolated dry run)", () => {
  it("audits up to 20 real articles within the 20-attempt cap", async () => {
    const { runAudit, createRealProvider } = await import("./fn11-audit");
    const { collectSportsNews } = await import("./feeds");
    const provider = createRealProvider();
    const { articles } = provider ? await collectSportsNews() : { articles: [] };
    const report = await runAudit(articles, provider);
    mkdirSync(out!, { recursive: true });
    // GITHUB_SHA is the WORKFLOW commit, which can differ from the checked-out ref: record the real checked-out HEAD too.
    let checkedOut: string | null = null;
    try { checkedOut = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim(); } catch { checkedOut = null; }
    writeFileSync(join(out!, "fn11-d-report.json"), JSON.stringify({ generatedAt: new Date().toISOString(), checkedOutCommit: checkedOut, workflowCommit: process.env.GITHUB_SHA ?? null, ...report }, null, 2));
    expect(report.status, "BLOCKED/INCOMPLETE: see report").toBe("COMPLETE");
    expect(("providerAttempts" in report ? report.providerAttempts : report.attempts.length)).toBeLessThanOrEqual(20);
  }, 20 * 60_000);
});
