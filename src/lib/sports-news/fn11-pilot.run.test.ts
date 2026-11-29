import { execFileSync } from "node:child_process";
import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

/**
 * OPT-IN FN11-D5 content pilot (skipped in `npm run check`; NOT activated). Runs only in a future, owner-reviewed isolated job.
 * Needs FN11_D5_PILOT_OUT, FN11_D5_BUDGET_APPROVAL (exact token, see fn11-pilot.ts) and OPENAI_API_KEY/OPENAI_MODEL.
 * Reads public RSS/article pages (GET), at most 5 provider attempts, writes only the artifact dir. No DB / Telegram / publish.
 */
const out = process.env.FN11_D5_PILOT_OUT;
describe.skipIf(!out)("FN11-D5 content pilot (isolated dry run, max 5 provider calls)", () => {
  it("selects <=5 real stories and reports captions + image decisions for human review", async () => {
    const { runPilot, writePilotArtifacts, PILOT_PROVIDER_CAP } = await import("./fn11-pilot");
    const { createRealProvider } = await import("./fn11-audit");
    const { collectSportsNews } = await import("./feeds");
    const approval = process.env.FN11_D5_BUDGET_APPROVAL;
    const provider = approval ? createRealProvider() : null;
    const { articles } = provider ? await collectSportsNews() : { articles: [] };
    const { report, previews } = await runPilot(articles, provider, { approval });
    let checkedOut: string | null = null;
    try { checkedOut = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim(); } catch { checkedOut = null; }
    writePilotArtifacts(out!, report, previews, { checkedOutCommit: checkedOut, workflowCommit: process.env.GITHUB_SHA ?? null });
    expect(report.status, "BLOCKED/INCOMPLETE: see report").toBe("COMPLETE");
    if (report.status !== "BLOCKED") expect(report.provider.attempts).toBeLessThanOrEqual(PILOT_PROVIDER_CAP);
  }, 20 * 60_000);
});
