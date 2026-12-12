import { randomUUID } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { entities } from "./fixtures";
import { ingestSource } from "./ingest";
import { runGenerationResult } from "./result-runner";
import { QC_CODE_VERSION } from "./checks";
import { acquireStoryOriginal } from "../variant-images/acquire";
import { runImageCompletion } from "../variant-images/complete";
import { URL_, psql, rpc, sha } from "../pg-test/harness";
/**
 * CP06 §4.4 on a DISPOSABLE Postgres, real RPCs end to end: TWO same-platform channels of ONE selection -> shared single original + single derivative, exactly
 * two exact-revision bindings, differentiation round over the pinned set; a near-duplicate fails deterministically (the later channel in (platform, channel_id)
 * order), the regenerate opens round 2 which RE-EVALUATES the already-passing sibling against the NEW set hash (no stale verdict). Offline fixtures only, no
 * activation/publish. Skipped unless CP06_PG_URL is set. The active-regression warning is NOT covered here (separate checkpoint, not implemented).
 */
const NS = randomUUID().slice(0, 8);
const [WS, OWNER, MGR] = [randomUUID(), randomUUID(), randomUUID()];
const [PV, PH] = ["cp05-2026-12-08", "40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc"];
const SOFT_A = [
  "Người hâm mộ hẳn đang rất mong chờ những diễn biến tiếp theo của hai đội.",
  "Bạn nghĩ đội nào sẽ có hành trình đáng xem hơn trong thời gian tới?",
  "Cứ thoải mái để lại suy nghĩ của bạn bên dưới, mỗi góc nhìn đều đáng được lắng nghe.",
  "Mỗi mùa giải đều mang đến những câu chuyện riêng để cộng đồng cùng trò chuyện và chia sẻ.",
  "Nếu bạn thích theo dõi bóng đá, hãy ghé lại kênh để cùng cập nhật những tin tức sắp tới nhé.",
  "Cảm ơn bạn đã dành thời gian ghé qua, hẹn gặp lại ở những bản tin tiếp theo.",
];
const SOFT_B = [
  "Cộng đồng yêu bóng đá hẳn còn rất nhiều điều muốn bàn luận trong những ngày tới.",
  "Bạn mong chờ điều gì nhất ở hành trình sắp tới của cả hai đội?",
  "Hãy chia sẻ cảm nhận riêng của bạn ở phần bình luận, chúng tôi rất muốn được đọc.",
  "Bóng đá luôn có cách tạo nên những khoảnh khắc để mọi người gặp gỡ và kết nối với nhau.",
  "Đừng quên theo dõi kênh thường xuyên để không bỏ lỡ những cập nhật mới nhất nhé.",
  "Xin cảm ơn bạn đã đồng hành cùng chúng tôi, mong sớm được gặp lại ở những lần cập nhật kế tiếp.",
];
const seg = (text: string, intent: string, claim_ids: string[] = []) => ({ field: "body", text, break_after: false, intent, claim_ids });
const output = (output_id: string, soft: string[], ids: string[]) => ({
  output_id, hashtags: [], emoji_used: false, segments: [seg("FC Alpha thắng Beta United 2-1.", "assert", ids), ...soft.map((t) => seg(t, "rhetoric"))],
});

describe.skipIf(!URL_)("CP06 multi-channel same-selection differentiation (real PG)", () => {
  it("shared original/derivative, two exact bindings, near-duplicate round fail -> regenerate -> round 2 re-evaluates the passing sibling", async () => {
    const env = (c: string) => "v1.k1abcd." + "S".repeat(22) + "." + "I".repeat(16) + "." + "T".repeat(22) + "." + c.repeat(40);
    const [hub, c1, c2, reg, pol] = psql(`
insert into auth.users (id,email) values ('${OWNER}','${NS}-o@example.test'),('${MGR}','${NS}-m@example.test');
insert into public.workspaces (id,name,created_by) values ('${WS}','CP06 diff WS','${OWNER}');
insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${MGR}','admin');
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.create_hub('${WS}','Diff Hub','hub-${NS}') as hub \\gset
select public.grant_hub_member('${WS}', :'hub', '${MGR}', 'manager');
select public.create_content_profile('${WS}', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel('${WS}', :'hub', 'telegram', 'D1', '-100${Math.floor(Math.random() * 1e9)}') as c1 \\gset
select public.create_channel('${WS}', :'hub', 'telegram', 'D2', '-100${Math.floor(Math.random() * 1e9)}') as c2 \\gset
-- differentiation exempts channels whose resolved profiles are identical (design §4.4): give D2 its own channel profile (different tone)
select public.create_content_profile('${WS}', :'hub', 'channel', null, null, :'c2', 'D2 profile', true) as p2 \\gset
select public.save_content_profile_revision('${WS}', :'hub', :'p2', 1, '{"schema":1,"fields":{"tone":{"value":"energetic"}}}');
select public.store_channel_credential('${WS}', :'hub', :'c1', 1, 'k1abcd', '${env("A")}');
select public.store_channel_credential('${WS}', :'hub', :'c2', 1, 'k1abcd', '${env("B")}');
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where id in (:'c1', :'c2');
insert into contentpilot_private.cp06_generation_config values ('${WS}', :'hub', 90);
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.set_cp06_hub_enabled('${WS}', :'hub', true);
select public.publish_entity_registry('${WS}', :'hub', 'pg-${NS}', '${JSON.stringify(entities).replace(/'/g, "''")}'::jsonb, '["Báo Mẫu"]'::jsonb) as reg \\gset
select public.publish_source_rights_policy('${WS}', :'hub', 'pg-${NS}', array['cdn.example','example.test'], true) as pol \\gset
select public.set_generation_budget('${WS}', :'hub', 500000, 90);
reset role;
select :'hub' || ',' || :'c1' || ',' || :'c2' || ',' || :'reg' || ',' || :'pol';`).split("\n").pop()!.split(",");
    const chans = [c1, c2].sort(); // deterministic differentiation order: (platform, channel_id)

    async function prepare(key: string, rssImageUrl: string) {
      const ing = await ingestSource({ rpc, workspaceId: WS, hubId: hub, storyId: null, eventKey: key, identityVersion: "event-v4", identityResolved: true,
        sourceUrl: `https://example.test/${key}`, title: "FC Alpha thắng Beta United 2-1.", summary: "", rssImageUrl, registryId: reg, rightsPolicyId: pol });
      const sel = psql(`set role authenticated; select set_config('request.jwt.claim.sub','${MGR}',false);
select public.create_variant_selection('${WS}','${hub}','${ing.storyId}', array['${c1}','${c2}']::uuid[], '${PV}', '${PH}', '${QC_CODE_VERSION}', 'req-${key}');`).split("\n").pop()!.replace(/^"|"$/g, "");
      const selectionId = /^[0-9a-f-]{36}$/.test(sel) ? sel : (JSON.parse(sel).selection_id ?? JSON.parse(sel).id);
      await rpc("create_generation_batches", { p_workspace_id: WS, p_hub_id: hub, p_selection_id: selectionId,
        p_channels: chans.map((channel_id) => ({ channel_id, compat_key: sha("compat"), language: "vi" })), p_reason: "initial", p_attempt: 1 });
      return { ing, selectionId };
    }
    let n = 0;
    // reserve + claim the newest planned batch of the selection, then settle it through the real runner with the given per-channel output text
    async function settle(selectionId: string, factIds: string[], soft: Record<string, string[]>) {
      const batchId = psql(`select b.id from public.cv_generation_batches b join public.cv_batch_state s on s.batch_id=b.id where b.selection_id='${selectionId}' and s.status='planned' order by b.created_at desc limit 1`);
      const token = randomUUID();
      expect((await rpc("reserve_generation_budget", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_request_hash: sha(`diff#${++n}`), p_in_bytes: 1000, p_overhead: 100, p_out_cap: 1000 }) as { result: string }).result).toBe("reserved");
      expect(await rpc("claim_batch_for_send", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_claim_token: token })).toBe("t");
      const map = psql(`select channel_id || ',' || output_id from public.cv_batch_channels where batch_id='${batchId}'`).split("\n").map((l) => l.split(","));
      const outputs = map.map(([ch, oid]) => output(oid, soft[ch], factIds));
      await runGenerationResult({ rpc, workspaceId: WS, hubId: hub, batchId, claimToken: token, usage: 1500, response: { text: JSON.stringify({ outputs }) } });
    }
    const png = (c: string) => sharp({ create: { width: 900, height: 700, channels: 3, background: c } }).png().toBuffer();
    const complete = async (selectionId: string, round: number, routes: Record<string, Uint8Array>) => {
      const seen: string[] = [];
      const fetchImpl = (async (u: string) => { seen.push(u); const b = routes[u]; return b ? new Response(b as BodyInit, { status: 200, headers: { "content-type": "image/png" } }) : new Response("", { status: 404 }); }) as unknown as typeof fetch;
      const r = await runImageCompletion({ rpc, workspaceId: WS, hubId: hub, selectionId, round, acquire: (i, policy) => acquireStoryOriginal(i, { fetch: fetchImpl, allowedHosts: policy.allowedHosts }) });
      return { r, seen };
    };
    const latest = (st: string, ch: string) => psql(`select outcome || ',' || coalesce(reason_code,'') from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${st}' order by seq desc limit 1`);
    const count = (sql: string) => psql(sql);

    // ---------- (A) distinct valid outputs: one original + one derivative shared by both channels, exactly two bindings, both pass
    const A = await prepare("event-diff-a-1", "https://cdn.example/a.png");
    await settle(A.selectionId, A.ing.factIds, { [chans[0]]: SOFT_A, [chans[1]]: SOFT_B });
    expect(latest(A.ing.storyId, chans[0])).toBe("qc_text_pass,");
    expect(latest(A.ing.storyId, chans[1])).toBe("qc_text_pass,");
    const bytesA = await png("#224466");
    const a1 = await complete(A.selectionId, 1, { "https://cdn.example/a.png": bytesA });
    expect(a1.r).toMatchObject({ status: "done", bound: 2, skippedNoImage: 0, fetched: true });
    expect(a1.seen).toEqual(["https://cdn.example/a.png"]); // pinned RSS first, exactly one fetch for two channels, no article, no search
    expect(count(`select count(*) from public.cv_image_assets where story_id='${A.ing.storyId}'`)).toBe("1");
    expect(count(`select count(*) from public.cv_image_derivatives d join public.cv_image_assets a on a.id=d.asset_id where a.story_id='${A.ing.storyId}'`)).toBe("1");
    expect(count(`select count(*) from public.cv_variant_asset_bindings b join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${A.ing.storyId}' and r.revision=1`)).toBe("2");
    expect(latest(A.ing.storyId, chans[0])).toBe("qc_pass,");
    expect(latest(A.ing.storyId, chans[1])).toBe("qc_pass,");
    expect(count(`select count(distinct channel_id) from public.cv_differentiation_verdicts where selection_id='${A.selectionId}' and round=1 and result='pass'`)).toBe("2");
    // a second completion run is a pure no-op: nothing fetched, nothing rebound
    const a2 = await complete(A.selectionId, 2, {});
    expect(a2.seen).toEqual([]);
    expect(a2.r).toMatchObject({ status: "done", bound: 0, fetched: false });

    // ---------- (B) near-duplicate: both channels get the SAME text -> the later channel fails round 1 deterministically, the earlier passes
    const B = await prepare("event-diff-b-1", "https://cdn.example/b.png");
    await settle(B.selectionId, B.ing.factIds, { [chans[0]]: SOFT_A, [chans[1]]: SOFT_A });
    const b1 = await complete(B.selectionId, 1, { "https://cdn.example/b.png": await png("#884422") });
    expect(b1.r).toMatchObject({ status: "done", bound: 2, fetched: true });
    expect(latest(B.ing.storyId, chans[0])).toBe("qc_pass,");
    expect(latest(B.ing.storyId, chans[1])).toBe("qc_fail,insufficient_differentiation");
    const hash1 = count(`select distinct input_set_hash from public.cv_differentiation_rounds where selection_id='${B.selectionId}' and round=1`);
    // the failed channel is retried by the REAL readiness guard: the next completion call plans the regenerate and refuses to fetch/bind/round
    const b2 = await complete(B.selectionId, 2, {});
    expect(b2.r).toEqual({ status: "waiting_retry", planned: 1 });
    expect(b2.seen).toEqual([]);
    expect(count(`select count(*) from public.cv_generation_batches where selection_id='${B.selectionId}'`)).toBe("2"); // 1 initial + exactly 1 regenerate
    expect(count(`select string_agg(channel_id::text, ',') from public.cv_batch_channels bc join public.cv_generation_batches b on b.id=bc.batch_id where b.selection_id='${B.selectionId}' and b.attempt=2`)).toBe(chans[1]);
    // regenerate settles with distinct text -> revision 2 of the failed channel only; the passing sibling keeps revision 1 / qc_pass
    await settle(B.selectionId, B.ing.factIds, { [chans[1]]: SOFT_B });
    expect(latest(B.ing.storyId, chans[1])).toBe("qc_text_pass,");
    expect(latest(B.ing.storyId, chans[0])).toBe("qc_pass,");
    // round 2: membership = the passing sibling (qc_pass rev 1) + the new text-pass rev 2; the set hash CHANGED, and BOTH channels get a fresh verdict
    const b3 = await complete(B.selectionId, 2, {});
    expect(b3.seen).toEqual([]); // original + derivative reused from the cache: no fetch
    expect(b3.r).toMatchObject({ status: "done", bound: 1, fetched: false });
    expect(count(`select count(distinct input_set_hash) from public.cv_differentiation_rounds where selection_id='${B.selectionId}'`)).toBe("2");
    const hash2 = count(`select distinct input_set_hash from public.cv_differentiation_rounds where selection_id='${B.selectionId}' and round=2`);
    expect(hash2).not.toBe(hash1);
    expect(count(`select string_agg(channel_id::text || ':' || revision || ':' || result, ',' order by channel_id) from public.cv_differentiation_verdicts where selection_id='${B.selectionId}' and round=2`))
      .toBe(`${chans[0]}:1:pass,${chans[1]}:2:pass`);
    expect(latest(B.ing.storyId, chans[0])).toBe("qc_pass,");
    expect(latest(B.ing.storyId, chans[1])).toBe("qc_pass,");
    // one original + one derivative for the story; three bindings in total (rev1 x2, rev2 x1); nothing activated
    expect(count(`select count(*) from public.cv_image_assets where story_id='${B.ing.storyId}'`)).toBe("1");
    expect(count(`select count(*) from public.cv_image_derivatives d join public.cv_image_assets a on a.id=d.asset_id where a.story_id='${B.ing.storyId}'`)).toBe("1");
    expect(count(`select count(*) from public.cv_variant_asset_bindings b join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${B.ing.storyId}'`)).toBe("3");
    expect(count(`select count(*) from public.cv_variants where story_id in ('${A.ing.storyId}','${B.ing.storyId}') and active_revision is not null`)).toBe("0");
  }, 180_000);
});
