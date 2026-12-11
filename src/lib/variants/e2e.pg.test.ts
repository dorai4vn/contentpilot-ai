import { createHash, randomUUID } from "node:crypto";
import { execFileSync } from "node:child_process";
import { describe, expect, it, vi } from "vitest";
vi.mock("server-only", () => ({}));
import { entities } from "./fixtures";
import { ingestSource } from "./ingest";
import { runGenerationResult } from "./result-runner";
import { QC_CODE_VERSION } from "./checks";
/**
 * CP06 TS <-> real engine RPCs on a DISPOSABLE Postgres (psql transport, no service-role): ingestSource -> create_variant_selection -> create_generation_batches
 * -> reserve/claim -> runGenerationResult with an injected OFFLINE model response (valid, then wrong score). Skipped unless CP06_PG_URL is set
 * (tests/db/concurrency/cp06_e2e_adapter.sh sets it). Never point it at a real database. No image/retry/differentiation here (separate checkpoints).
 */
const URL_ = process.env.CP06_PG_URL;
const psql = (sql: string) => execFileSync("psql", [URL_!, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1"], { input: sql, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] }).trim();
const lit = (v: unknown): string => v === null ? "null" : typeof v === "boolean" ? String(v) : typeof v === "string" ? `'${v.replace(/'/g, "''")}'` : typeof v === "number" ? String(v) : `'${JSON.stringify(v).replace(/'/g, "''")}'::jsonb`;
const rpc = async (fn: string, args: Record<string, unknown>) => {
  const call = Object.entries(args).map(([k, v]) => `${k} => ${lit(v)}`).join(", ");
  const out = psql(`set role contentpilot_cp06_engine; select public.${fn}(${call});`).split("\n").filter((l) => l !== "SET").pop() ?? "";
  try { return JSON.parse(out); } catch { return out; }
};
const sha = (t: string) => createHash("sha256").update(t).digest("hex");
const [WS, OWNER, MGR] = ["c0e20000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-0000000c0e21", "00000000-0000-0000-0000-0000000c0e22"];
const [PV, PH] = ["cp05-2026-12-08", "40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc"];
// body text must sit near the preset's target_length (600 chars, +-30%) or QC rightly fails length_target
const PAD = " Khán giả trên khán đài đã có một buổi tối đáng nhớ, với nhịp độ trận đấu được duy trì cao ngay từ những phút đầu tiên. Hai bên liên tục tạo ra các tình huống nguy hiểm trước khung thành, nhưng hàng phòng ngự đều thể hiện sự tập trung cần thiết. Huấn luyện viên đội chủ nhà cho biết ông hài lòng với tinh thần thi đấu của các cầu thủ sau một giai đoạn nhiều thử thách, và mong muốn giữ được phong độ trong những vòng đấu sắp tới.";
const out = (output_id: string, text: string, claim_ids: string[]) => ({ output_id, segments: [{ field: "body", text, break_after: false, intent: "assert", claim_ids }], hashtags: [], emoji_used: false });

describe.skipIf(!URL_)("CP06 ingestSource -> selection -> batch -> claim -> runGenerationResult (real PG)", () => {
  it("valid output settles as qc_text_pass revision; wrong score settles as qc_fail; exact replay is idempotent", async () => {
    const env = (n: number, body: string) => "v1." + "k1abcd" + "." + "S".repeat(22) + "." + "I".repeat(16) + "." + "T".repeat(22) + "." + body + String(n).slice(0, 0);
    const [hub, ch] = psql(`
insert into auth.users (id,email) values ('${OWNER}','c0e2-o@example.test'),('${MGR}','c0e2-m@example.test');
insert into public.workspaces (id,name,created_by) values ('${WS}','CP06 e2e WS','${OWNER}');
insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${MGR}','admin');
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.create_hub('${WS}','E2E Hub','c0e2-hub') as hub \\gset
select public.grant_hub_member('${WS}', :'hub', '${MGR}', 'manager');
select public.create_content_profile('${WS}', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel('${WS}', :'hub', 'telegram', 'E1', '-1009900000001') as ch \\gset
select public.store_channel_credential('${WS}', :'hub', :'ch', 1, 'k1abcd', '${env(1, "A".repeat(40))}');
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where id = :'ch';
insert into contentpilot_private.cp06_generation_config values ('${WS}', :'hub', 90);
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.set_cp06_hub_enabled('${WS}', :'hub', true);
select public.set_generation_budget('${WS}', :'hub', 50000, 90);
reset role;
select :'hub' || ',' || :'ch';`).split("\n").pop()!.split(",");

    async function prepare(key: string, title: string) {
      const ing = await ingestSource({ rpc, workspaceId: WS, hubId: hub, storyId: null, eventKey: key, identityVersion: "event-v4", identityResolved: true,
        sourceUrl: `https://example.test/${key}`, title, summary: "", rssImageUrl: null, entities });
      expect(ing.factIds).toHaveLength(1);
      const sel = psql(`set role authenticated; select set_config('request.jwt.claim.sub','${MGR}',false);
select public.create_variant_selection('${WS}','${hub}','${ing.storyId}', array['${ch}']::uuid[], '${PV}', '${PH}', '${QC_CODE_VERSION}', 'req-${key}');`).split("\n").pop()!.replace(/^"|"$/g, "");
      const selectionId = /^[0-9a-f-]{36}$/.test(sel) ? sel : (JSON.parse(sel).selection_id ?? JSON.parse(sel).id);
      await rpc("create_generation_batches", { p_workspace_id: WS, p_hub_id: hub, p_selection_id: selectionId, p_channels: [{ channel_id: ch, compat_key: sha("compat"), language: "vi" }], p_reason: "initial", p_attempt: 1 });
      const batchId = psql(`select id from public.cv_generation_batches where selection_id='${selectionId}' order by chunk limit 1`);
      const token = randomUUID();
      expect((await rpc("reserve_generation_budget", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_request_hash: sha(key), p_in_bytes: 1000, p_overhead: 100, p_out_cap: 1000 }) as { result: string }).result).toBe("reserved");
      expect(await rpc("claim_batch_for_send", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_claim_token: token })).toBe("t");
      return { ing, batchId, token, outputId: psql(`select output_id from public.cv_batch_channels where batch_id='${batchId}'`) };
    }
    const run = (p: Awaited<ReturnType<typeof prepare>>, text: string, usage = 1500) =>
      runGenerationResult({ rpc, workspaceId: WS, hubId: hub, batchId: p.batchId, claimToken: p.token, usage, response: { text: JSON.stringify({ outputs: [out(p.outputId, text, p.ing.factIds)] }) } });

    const ok = await prepare("event-ok-1", "FC Alpha thắng Beta United 2-1.");
    const r1 = await run(ok, "FC Alpha thắng Beta United 2-1 trong trận đấu tối qua." + PAD) as { revisions?: number };
    expect(r1.revisions).toBe(1);
    expect(psql(`select outcome from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${ok.ing.storyId}' order by seq desc limit 1`)).toBe("qc_text_pass");
    expect(psql(`select count(*) from public.cv_variant_revisions where story_id='${ok.ing.storyId}'`)).toBe("1");
    expect(psql(`select count(*) from public.cv_variant_revision_facts where story_id='${ok.ing.storyId}' and fact_id='${ok.ing.factIds[0]}'`)).toBe("1");
    // exact retry (same token/response/usage): replayed, still one revision
    expect(((await run(ok, "FC Alpha thắng Beta United 2-1 trong trận đấu tối qua." + PAD)) as { replayed?: boolean }).replayed).toBe(true);
    expect(psql(`select count(*) from public.cv_variant_revisions where story_id='${ok.ing.storyId}'`)).toBe("1");

    const bad = await prepare("event-bad-1", "FC Alpha thắng Beta United 3-0.");
    await run(bad, "FC Alpha thắng Beta United 5-0 trong trận đấu tối qua." + PAD);
    expect(psql(`select outcome from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${bad.ing.storyId}' order by seq desc limit 1`)).toBe("qc_fail");
    expect(psql(`select count(*) from public.cv_variant_qc_results q join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${bad.ing.storyId}' and q.rule_id='facts' and q.result='fail'`)).toBe("1");
  }, 120_000);
});
