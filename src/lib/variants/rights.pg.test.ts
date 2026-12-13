import { randomUUID } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { entities } from "./fixtures";
import { ingestSource } from "./ingest";
import { runGenerationResult } from "./result-runner";
import { QC_CODE_VERSION } from "./checks";
import { runImageCompletion } from "../variant-images/complete";
import { URL_, psql, rpc, sha } from "../pg-test/harness";

/**
 * CP06 source-rights scenarios on a DISPOSABLE Postgres, real engine RPCs, OFFLINE transport only (no live network): explicit deny, missing policy, redirect to a
 * non-authorized host, and a cached original that a newer pinned policy no longer covers. Each case asserts no unauthorized fetch, no asset persisted, no binding.
 */
const NS = randomUUID().slice(0, 8);
const [WS, OWNER, MGR] = [randomUUID(), randomUUID(), randomUUID()];
const [PV, PH] = ["cp05-2026-12-08", "40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc"];
const SOFT = [
  "Người hâm mộ hẳn đang rất mong chờ những diễn biến tiếp theo của hai đội.",
  "Bạn nghĩ đội nào sẽ có hành trình đáng xem hơn trong thời gian tới?",
  "Cứ thoải mái để lại suy nghĩ của bạn bên dưới, mỗi góc nhìn đều đáng được lắng nghe.",
  "Mỗi mùa giải đều mang đến những câu chuyện riêng để cộng đồng cùng trò chuyện và chia sẻ.",
  "Nếu bạn thích theo dõi bóng đá, hãy ghé lại kênh để cùng cập nhật những tin tức sắp tới nhé.",
  "Cảm ơn bạn đã dành thời gian ghé qua, hẹn gặp lại ở những bản tin tiếp theo.",
];
const seg = (text: string, intent: string, claim_ids: string[] = []) => ({ field: "body", text, break_after: false, intent, claim_ids });

describe.skipIf(!URL_)("CP06 source rights on real RPCs (offline transport)", () => {
  it("deny / missing policy / redirect to unauthorized host / cached asset vs newer policy: nothing unauthorized is fetched, persisted or bound", async () => {
    const env = "v1.k1abcd." + "S".repeat(22) + "." + "I".repeat(16) + "." + "T".repeat(22) + "." + "A".repeat(40);
    const [hub, ch, reg, pOk, pDeny, pOther] = psql(`
insert into auth.users (id,email) values ('${OWNER}','${NS}-o@example.test'),('${MGR}','${NS}-m@example.test');
insert into public.workspaces (id,name,created_by) values ('${WS}','CP06 rights WS','${OWNER}');
insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${MGR}','admin');
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.create_hub('${WS}','Rights Hub','hub-${NS}') as hub \\gset
select public.grant_hub_member('${WS}', :'hub', '${MGR}', 'manager');
select public.create_content_profile('${WS}', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel('${WS}', :'hub', 'telegram', 'R1', '-100${Math.floor(Math.random() * 1e9)}') as ch \\gset
select public.store_channel_credential('${WS}', :'hub', :'ch', 1, 'k1abcd', '${env}');
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where id = :'ch';
insert into contentpilot_private.cp06_generation_config values ('${WS}', :'hub', 90);
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.set_cp06_hub_enabled('${WS}', :'hub', true);
select public.publish_entity_registry('${WS}', :'hub', 'pg-${NS}', '${JSON.stringify(entities).replace(/'/g, "''")}'::jsonb, '["Báo Mẫu"]'::jsonb) as reg \\gset
select public.publish_source_rights_policy('${WS}', :'hub', 'ok-${NS}', array['cdn.example','example.test'], true) as pok \\gset
select public.publish_source_rights_policy('${WS}', :'hub', 'deny-${NS}', array['cdn.example','example.test'], false) as pdeny \\gset
select public.publish_source_rights_policy('${WS}', :'hub', 'other-${NS}', array['other.example','example.test'], true) as pother \\gset
select public.set_generation_budget('${WS}', :'hub', 500000, 90);
reset role;
select :'hub' || ',' || :'ch' || ',' || :'reg' || ',' || :'pok' || ',' || :'pdeny' || ',' || :'pother';`).split("\n").pop()!.split(",");

    let n = 0;
    async function prepare(key: string, rssImageUrl: string, rightsPolicyId: string | undefined, storyId: string | null = null, summary = "") {
      const ing = await ingestSource({ rpc, workspaceId: WS, hubId: hub, storyId, eventKey: key, identityVersion: "event-v4", identityResolved: true,
        sourceUrl: `https://example.test/${key}`, title: "FC Alpha thắng Beta United 2-1.", summary, rssImageUrl, registryId: reg, ...(rightsPolicyId ? { rightsPolicyId } : {}) });
      const sel = psql(`set role authenticated; select set_config('request.jwt.claim.sub','${MGR}',false);
select public.create_variant_selection('${WS}','${hub}','${ing.storyId}', array['${ch}']::uuid[], '${PV}', '${PH}', '${QC_CODE_VERSION}', 'req-${key}-${++n}');`).split("\n").pop()!.replace(/^"|"$/g, "");
      const selectionId = /^[0-9a-f-]{36}$/.test(sel) ? sel : (JSON.parse(sel).selection_id ?? JSON.parse(sel).id);
      await rpc("create_generation_batches", { p_workspace_id: WS, p_hub_id: hub, p_selection_id: selectionId,
        p_channels: [{ channel_id: ch, compat_key: sha("compat"), language: "vi" }], p_reason: "initial", p_attempt: 1 });
      const batchId = psql(`select b.id from public.cv_generation_batches b join public.cv_batch_state s on s.batch_id=b.id where b.selection_id='${selectionId}' and s.status='planned' order by b.created_at desc limit 1`);
      const token = randomUUID();
      expect((await rpc("reserve_generation_budget", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_request_hash: sha(`rights#${n}`), p_in_bytes: 1000, p_overhead: 100, p_out_cap: 1000 }) as { result: string }).result).toBe("reserved");
      expect(await rpc("claim_batch_for_send", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_claim_token: token })).toBe("t");
      const oid = psql(`select output_id from public.cv_batch_channels where batch_id='${batchId}'`);
      const outputs = [{ output_id: oid, hashtags: [], emoji_used: false, segments: [seg("FC Alpha thắng Beta United 2-1.", "assert", ing.factIds), ...SOFT.map((t) => seg(t, "rhetoric"))] }];
      await runGenerationResult({ rpc, workspaceId: WS, hubId: hub, batchId, claimToken: token, usage: 1500, response: { text: JSON.stringify({ outputs }) } });
      return { ing, selectionId };
    }
    const png = (c: string) => sharp({ create: { width: 900, height: 700, channels: 3, background: c } }).png().toBuffer();
    const run = async (selectionId: string, routes: Record<string, () => Response>) => {
      const seen: string[] = [];
      const fetchImpl = (async (u: string) => { seen.push(u); const f = routes[u]; return f ? f() : new Response("", { status: 404 }); }) as unknown as typeof fetch;
      return { r: await runImageCompletion({ rpc, workspaceId: WS, hubId: hub, selectionId, round: 1, fetch: fetchImpl }), seen };
    };
    const img = async (c: string) => { const b = await png(c); return () => new Response(b as BodyInit, { status: 200, headers: { "content-type": "image/png" } }); };
    // seq is per (selection, channel): always scope by selection_id, never by story alone
    const latest = (sel: string) => psql(`select outcome || ',' || coalesce(reason_code,'') from public.cv_channel_outcomes where channel_id='${ch}' and selection_id='${sel}' order by seq desc limit 1`);
    const assets = (st: string) => psql(`select count(*) from public.cv_image_assets where story_id='${st}'`);
    const binds = (st: string) => psql(`select count(*) from public.cv_variant_asset_bindings where story_id='${st}'`);

    // (1) explicit deny: no fetch at all, durable skipped:no_image, nothing persisted/bound
    const D = await prepare("event-r-deny", "https://cdn.example/d.png", pDeny);
    const d = await run(D.selectionId, { "https://cdn.example/d.png": await img("#112233") });
    expect(d.seen).toEqual([]);
    expect(d.r).toMatchObject({ status: "done", bound: 0, skippedNoImage: 1, fetched: false });
    expect(latest(D.selectionId)).toBe("skipped,no_image");
    expect([assets(D.ing.storyId), binds(D.ing.storyId)]).toEqual(["0", "0"]);

    // (2) missing policy: blocked before any fetch, nothing written, outcome still text-pass (fixable by pinning a policy)
    const M = await prepare("event-r-missing", "https://cdn.example/m.png", undefined);
    const m = await run(M.selectionId, { "https://cdn.example/m.png": await img("#223344") });
    expect(m.seen).toEqual([]);
    expect(m.r).toEqual({ status: "blocked", reason: "rights_policy_missing" });
    expect(latest(M.selectionId)).toBe("qc_text_pass,");
    expect([assets(M.ing.storyId), binds(M.ing.storyId)]).toEqual(["0", "0"]);

    // (3) RSS redirects to a non-authorized host: the redirect target is NEVER requested, article has no image => confirmed no_image, nothing persisted
    const R = await prepare("event-r-redirect", "https://cdn.example/r.png", pOk);
    const rd = await run(R.selectionId, { "https://cdn.example/r.png": () => new Response("", { status: 302, headers: { location: "https://evil.example/x.png" } }) });
    expect(rd.seen).not.toContain("https://evil.example/x.png");
    expect(rd.seen.every((u) => new URL(u).hostname.endsWith("example.test") || u.startsWith("https://cdn.example/"))).toBe(true);
    expect(rd.r).toMatchObject({ status: "done", bound: 0, skippedNoImage: 1 });
    expect(latest(R.selectionId)).toBe("skipped,no_image");
    expect([assets(R.ing.storyId), binds(R.ing.storyId)]).toEqual(["0", "0"]);

    // (4) cached original, then a NEWER source revision pinned to a policy that does not cover the cached asset's host: no reuse, no new binding, no fetch
    const A = await prepare("event-r-cache", "https://cdn.example/c.png", pOk);
    const a1 = await run(A.selectionId, { "https://cdn.example/c.png": await img("#334455") });
    expect(a1.r).toMatchObject({ status: "done", bound: 1, fetched: true });
    expect(assets(A.ing.storyId)).toBe("1");
    const bound1 = binds(A.ing.storyId);
    const A2 = await prepare("event-r-cache", "https://cdn.example/c.png", pOther, A.ing.storyId, "bản cập nhật");
    expect(A2.ing.storyId).toBe(A.ing.storyId);
    const a2 = await run(A2.selectionId, {});
    expect(a2.seen).toEqual([]);
    expect(a2.r).toMatchObject({ status: "done", bound: 0, fetched: false });
    expect(latest(A2.selectionId)).toBe("skipped,no_image");
    expect(latest(A.selectionId)).toBe("qc_pass,"); // old selection's QC pass untouched
    expect(binds(A.ing.storyId)).toBe(bound1); // the old exact-revision binding is untouched, the new revision gets none
  }, 120_000);
});
