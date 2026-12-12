import { createHash, randomUUID } from "node:crypto";
import { execFileSync } from "node:child_process";
import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { entities } from "./fixtures";
import { ingestSource } from "./ingest";
import { runGenerationResult } from "./result-runner";
import { planRetries } from "./retry-planner";
import { QC_CODE_VERSION } from "./checks";
import { acquireStoryOriginal } from "../variant-images/acquire";
import { runImageCompletion } from "../variant-images/complete";
/**
 * CP06 TS <-> real engine RPCs on a DISPOSABLE Postgres (psql transport, no service-role): ingestSource -> create_variant_selection -> create_generation_batches
 * -> reserve/claim -> runGenerationResult with an injected OFFLINE model response (valid, then wrong score). Skipped unless CP06_PG_URL is set
 * (tests/db/concurrency/cp06_e2e_adapter.sh sets it). Never point it at a real database. No image/retry/differentiation here (separate checkpoints).
 */
const URL_ = process.env.CP06_PG_URL;
const psql = (sql: string) => execFileSync("psql", [URL_!, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1"], { input: sql, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] }).trim();
const lit = (v: unknown): string => v === null ? "null" : typeof v === "boolean" ? String(v) : typeof v === "string" ? (v.startsWith("\\x") ? `'${v}'::bytea` : `'${v.replace(/'/g, "''")}'`) : typeof v === "number" ? String(v) : `'${JSON.stringify(v).replace(/'/g, "''")}'::jsonb`;
const rpc = async (fn: string, args: Record<string, unknown>) => {
  const call = Object.entries(args).map(([k, v]) => `${k} => ${lit(v)}`).join(", ");
  let out: string;
  try { out = psql(`\\set VERBOSITY verbose\nset role contentpilot_cp06_engine; select public.${fn}(${call});`).split("\n").filter((l) => l !== "SET").pop() ?? ""; }
  catch (e) { // psql has no SQLSTATE on the thrown error: recover it from the verbose message so callers can branch on it like on a real Postgres error
    const m = /ERROR:\s+(\w{5}):/.exec(String((e as { stderr?: unknown }).stderr ?? e));
    throw Object.assign(e as Error, { code: m?.[1] });
  }
  try { return JSON.parse(out); } catch { return out; }
};
const sha = (t: string) => createHash("sha256").update(t).digest("hex");
// unique namespace per run: repeatable on any disposable DB (fixed ids/emails would collide on a second run)
const NS = randomUUID().slice(0, 8);
const [WS, OWNER, MGR] = [randomUUID(), randomUUID(), randomUUID()];
const CHAT = `-100${Math.floor(Math.random() * 1e9)}`;
const [PV, PH] = ["cp05-2026-12-08", "40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc"];
// Only the first body segment states a match fact (linked to the pinned result claim). The rest are non-factual rhetoric/CTA: no digits, no names, no events,
// no quotes, no invented match detail. Rendered length must sit in the preset's length_target window (600 chars; blocking beyond +-30%, design QC length_target).
const SOFT = [
  "Người hâm mộ hẳn đang rất mong chờ những diễn biến tiếp theo của hai đội.",
  "Bạn nghĩ đội nào sẽ có hành trình đáng xem hơn trong thời gian tới?",
  "Cứ thoải mái để lại suy nghĩ của bạn bên dưới, mỗi góc nhìn đều đáng được lắng nghe.",
  "Mỗi mùa giải đều mang đến những câu chuyện riêng để cộng đồng cùng trò chuyện và chia sẻ.",
  "Nếu bạn thích theo dõi bóng đá, hãy ghé lại kênh để cùng cập nhật những tin tức sắp tới nhé.",
  "Cảm ơn bạn đã dành thời gian ghé qua, hẹn gặp lại ở những bản tin tiếp theo.",
];
const seg = (text: string, intent: string, claim_ids: string[] = [], field = "body") => ({ field, text, break_after: false, intent, claim_ids });
const out = (output_id: string, score: string, claim_ids: string[]) => ({
  output_id, hashtags: [], emoji_used: false,
  segments: [seg(`FC Alpha thắng Beta United ${score}.`, "assert", claim_ids), ...SOFT.map((t) => seg(t, "rhetoric"))],
});

describe.skipIf(!URL_)("CP06 ingestSource -> selection -> batch -> claim -> runGenerationResult (real PG)", () => {
  it("valid output settles as qc_text_pass revision; wrong score settles as qc_fail; exact replay is idempotent", async () => {
    const env = (n: number, body: string) => "v1." + "k1abcd" + "." + "S".repeat(22) + "." + "I".repeat(16) + "." + "T".repeat(22) + "." + body + String(n).slice(0, 0);
    const [hub, ch, reg, pol] = psql(`
insert into auth.users (id,email) values ('${OWNER}','${NS}-o@example.test'),('${MGR}','${NS}-m@example.test');
insert into public.workspaces (id,name,created_by) values ('${WS}','CP06 e2e WS','${OWNER}');
insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${MGR}','admin');
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.create_hub('${WS}','E2E Hub','hub-${NS}') as hub \\gset
select public.grant_hub_member('${WS}', :'hub', '${MGR}', 'manager');
select public.create_content_profile('${WS}', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_channel('${WS}', :'hub', 'telegram', 'E1', '${CHAT}') as ch \\gset
select public.store_channel_credential('${WS}', :'hub', :'ch', 1, 'k1abcd', '${env(1, "A".repeat(40))}');
reset role;
alter table public.social_channels disable trigger social_channels_enabled_guard;
update public.social_channels set enabled = true where id = :'ch';
insert into contentpilot_private.cp06_generation_config values ('${WS}', :'hub', 90);
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.set_cp06_hub_enabled('${WS}', :'hub', true);
select public.publish_entity_registry('${WS}', :'hub', 'pg-${NS}', ${lit(entities)}, '["Báo Mẫu"]'::jsonb) as reg \\gset
select public.publish_source_rights_policy('${WS}', :'hub', 'pg-${NS}', array['cdn.example','example.test'], true) as pol \\gset
select public.set_generation_budget('${WS}', :'hub', 50000, 90);
reset role;
select :'hub' || ',' || :'ch' || ',' || :'reg' || ',' || :'pol';`).split("\n").pop()!.split(",");

    async function prepare(key: string, title: string, rssImageUrl: string | null = null, reqKey = `req-${key}`, n = 1) {
      const ing = await ingestSource({ rpc, workspaceId: WS, hubId: hub, storyId: null, eventKey: key, identityVersion: "event-v4", identityResolved: true,
        sourceUrl: `https://example.test/${key}`, title, summary: "", rssImageUrl, registryId: reg, rightsPolicyId: pol });
      expect(ing.factIds).toHaveLength(1);
      const sel = psql(`set role authenticated; select set_config('request.jwt.claim.sub','${MGR}',false);
select public.create_variant_selection('${WS}','${hub}','${ing.storyId}', array['${ch}']::uuid[], '${PV}', '${PH}', '${QC_CODE_VERSION}', '${reqKey}');`).split("\n").pop()!.replace(/^"|"$/g, "");
      const selectionId = /^[0-9a-f-]{36}$/.test(sel) ? sel : (JSON.parse(sel).selection_id ?? JSON.parse(sel).id);
      await rpc("create_generation_batches", { p_workspace_id: WS, p_hub_id: hub, p_selection_id: selectionId, p_channels: [{ channel_id: ch, compat_key: sha("compat"), language: "vi" }], p_reason: "initial", p_attempt: 1 });
      return { ing, selectionId, ...(await reserveClaim(selectionId, key, n)) };
    }
    // reserve + claim the newest unreserved batch of a selection (exactly once each)
    async function reserveClaim(selectionId: string, key: string, n: number) {
      const batchId = psql(`select b.id from public.cv_generation_batches b join public.cv_batch_state s on s.batch_id=b.id where b.selection_id='${selectionId}' and s.status='planned' order by b.created_at desc limit 1`);
      const token = randomUUID();
      expect((await rpc("reserve_generation_budget", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_request_hash: sha(`${key}#${n}`), p_in_bytes: 1000, p_overhead: 100, p_out_cap: 1000 }) as { result: string }).result).toBe("reserved");
      expect(await rpc("claim_batch_for_send", { p_workspace_id: WS, p_hub_id: hub, p_batch_id: batchId, p_claim_token: token })).toBe("t");
      return { batchId, token, outputId: psql(`select output_id from public.cv_batch_channels where batch_id='${batchId}'`) };
    }
    const run = (p: { batchId: string; token: string; outputId: string; ing: { factIds: string[] } }, score: string, usage = 1500) =>
      runGenerationResult({ rpc, workspaceId: WS, hubId: hub, batchId: p.batchId, claimToken: p.token, usage, response: { text: JSON.stringify({ outputs: [out(p.outputId, score, p.ing.factIds)] }) } });

    const ok = await prepare("event-ok-1", "FC Alpha thắng Beta United 2-1.");
    const r1 = await run(ok, "2-1") as { revisions?: number };
    expect(r1.revisions).toBe(1);
    expect(psql(`select outcome from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${ok.ing.storyId}' order by seq desc limit 1`)).toBe("qc_text_pass");
    expect(psql(`select count(*) from public.cv_variant_revisions where story_id='${ok.ing.storyId}'`)).toBe("1");
    expect(psql(`select count(*) from public.cv_variant_revision_facts where story_id='${ok.ing.storyId}' and fact_id='${ok.ing.factIds[0]}'`)).toBe("1");
    // exact retry (same token/response/usage): replayed, still one revision
    expect(((await run(ok, "2-1")) as { replayed?: boolean }).replayed).toBe(true);
    expect(psql(`select count(*) from public.cv_variant_revisions where story_id='${ok.ing.storyId}'`)).toBe("1");
    // stable replay: answered from the stored row ONLY (no inputs read, no QC, no settlement call), so it cannot depend on current QC code/policy
    const ledger = () => psql(`select count(*) from public.cv_batch_results where batch_id='${ok.batchId}'`) + "|" + psql(`select string_agg(status || ':' || coalesce(actual_tokens,0) || ':' || settled_at::text, ',') from contentpilot_private.cv_budget_reservations where batch_id='${ok.batchId}'`);
    const before = ledger();
    const seen: string[] = [];
    const spy = async (name: string, args: Record<string, unknown>) => { seen.push(name); if (name !== "get_settled_result") throw new Error(`unexpected ${name}`); return rpc(name, args); };
    const replay = (over: { usage?: number | null; token?: string; score?: string }) => runGenerationResult({ rpc: spy, workspaceId: WS, hubId: hub, batchId: ok.batchId, claimToken: over.token ?? ok.token, usage: over.usage === undefined ? 1500 : over.usage,
      response: { text: JSON.stringify({ outputs: [out(ok.outputId, over.score ?? "2-1", ok.ing.factIds)] }) } });
    expect(((await replay({})) as { replayed?: boolean }).replayed).toBe(true);
    expect(seen).toEqual(["get_settled_result"]);
    await expect(replay({ usage: 1501 })).rejects.toMatchObject({ code: "CP614" });
    await expect(replay({ usage: null })).rejects.toMatchObject({ code: "CP614" });
    await expect(replay({ score: "2-0" })).rejects.toMatchObject({ code: "CP614" });
    await expect(replay({ token: randomUUID() })).rejects.toMatchObject({ code: "CP616" });
    expect(ledger()).toBe(before);
    expect(psql(`select count(*) from public.cv_variant_revisions where story_id='${ok.ing.storyId}'`)).toBe("1");

    const bad = await prepare("event-bad-1", "FC Alpha thắng Beta United 3-0.");
    await run(bad, "5-0");
    const latest = (st: string) => psql(`select outcome from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${st}' order by seq desc limit 1`);
    expect(latest(bad.ing.storyId)).toBe("qc_fail");
    expect(psql(`select count(*) from public.cv_variant_qc_results q join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${bad.ing.storyId}' and q.rule_id='facts' and q.result='fail'`)).toBe("1");

    // retry: the passed selection has nothing to plan; the failed one is planned from DB state only (language from pinned layers, no caller input)
    const scope = (selectionId: string) => ({ rpc, workspaceId: WS, hubId: hub, selectionId });
    const none = await planRetries(scope(ok.selectionId));
    expect(none.planned).toEqual([]);
    const plan = await planRetries(scope(bad.selectionId));
    expect(plan.planned).toEqual([{ attempt: 2, reason: "regenerate", channelIds: [ch], batches: 1 }]);
    expect(plan.feedback[0].items[0]).toMatchObject({ rule: "facts" });
    // idempotent planning: nothing further to plan while the new batch is outstanding (no duplicate batch)
    expect((await planRetries(scope(bad.selectionId))).planned).toEqual([]);
    expect(psql(`select count(*) from public.cv_generation_batches where selection_id='${bad.selectionId}'`)).toBe("2");
    const second = { ...bad, ...(await reserveClaim(bad.selectionId, "event-bad-1", 2)) };
    expect(second.batchId).not.toBe(bad.batchId);
    await run(second, "3-0");
    expect(latest(bad.ing.storyId)).toBe("qc_text_pass");
    // two immutable revisions; revision 1 is still the failed one
    expect(psql(`select string_agg(revision::text, ',' order by revision) from public.cv_variant_revisions where story_id='${bad.ing.storyId}'`)).toBe("1,2");
    expect(psql(`select count(*) from public.cv_variant_qc_results q join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${bad.ing.storyId}' and r.revision=1 and q.result='fail'`)).toBe("1");
    // exactly one reservation and one claim per batch, and the passed channel was never retried
    expect(psql(`select count(*) from public.cv_generation_batches where selection_id='${bad.selectionId}'`)).toBe("2");
    expect(psql(`select count(*) from public.cv_generation_batches where selection_id='${ok.selectionId}'`)).toBe("1");
    expect((await planRetries(scope(bad.selectionId))).planned).toEqual([]);
    const bad2 = await prepare("event-bad-2", "FC Alpha thắng Beta United 3-0.");
    await run(bad2, "5-0");
    const rssStory = await prepare("event-rss-1", "FC Alpha thắng Beta United 2-1.", "https://cdn.example/rss-c.png");
    await run(rssStory, "2-1");
    const badRss = { ...(await prepare("event-rss-2", "FC Alpha thắng Beta United 2-1.", "https://cdn.example/rss-d.png")), key: "event-rss-2" };
    await run(badRss, "2-1");

    // ---- image completion (offline fetch fixtures, trusted host policy, pinned RSS URL) -> exact-revision binding -> differentiation. No publish/activation.
    const png = (c: string, w = 900, h = 700) => sharp({ create: { width: w, height: h, channels: 3, background: c } }).png().toBuffer();
    const html = (img: string) => `<html><head><meta property="og:image" content="${img}"></head><body></body></html>`;
    const net = (routes: Record<string, { status?: number; type?: string; body?: Uint8Array | string } | "throw">) => {
      const seen: string[] = [];
      const fetchImpl = (async (u: string) => {
        seen.push(u); const r = routes[u];
        if (r === "throw") throw new Error("offline network error");
        if (!r) return new Response("", { status: 404, headers: { "content-type": "text/plain" } });
        return new Response((r.body ?? "") as BodyInit, { status: r.status ?? 200, headers: { "content-type": r.type ?? "image/png" } });
      }) as unknown as typeof fetch;
      return { seen, fetchImpl };
    };
    const complete = (selectionId: string, n: ReturnType<typeof net>) => runImageCompletion({ rpc, workspaceId: WS, hubId: hub, selectionId, round: 1,
      acquire: (i, policy) => acquireStoryOriginal(i, { fetch: n.fetchImpl, allowedHosts: policy.allowedHosts }) });
    const bindings = (st: string) => psql(`select count(*) from public.cv_variant_asset_bindings b join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${st}'`);
    const assets = (st: string) => psql(`select count(*) from public.cv_image_assets where story_id='${st}'`);

    // (a) retry outstanding: wrong score -> qc_fail with a retry eligible => the REAL completion code plans it, reports waiting_retry, fetches/binds/writes nothing else
    const nA = net({});
    const batchesOf = (sel: string) => psql(`select count(*) from public.cv_generation_batches where selection_id='${sel}'`);
    expect(batchesOf(bad2.selectionId)).toBe("1");
    expect(await complete(bad2.selectionId, nA)).toEqual({ status: "waiting_retry", planned: 1 });
    expect(batchesOf(bad2.selectionId)).toBe("2");
    // direct invocation while the retry batch is outstanding (planned, then reserved): no fetch, no asset, no new batch, no outcome row
    const outcomesOf = (st: string) => psql(`select count(*) from public.cv_channel_outcomes where story_id='${st}'`);
    const o0 = outcomesOf(bad2.ing.storyId);
    expect(await complete(bad2.selectionId, nA)).toEqual({ status: "waiting_retry", planned: 0 });
    const rc = await reserveClaim(bad2.selectionId, "event-bad-2", 2); // reserved + claimed (sent): still outstanding
    expect(await complete(bad2.selectionId, nA)).toEqual({ status: "waiting_retry", planned: 0 });
    expect(nA.seen).toEqual([]);
    expect(assets(bad2.ing.storyId)).toBe("0"); expect(bindings(bad2.ing.storyId)).toBe("0");
    expect(batchesOf(bad2.selectionId)).toBe("2"); expect(outcomesOf(bad2.ing.storyId)).toBe(o0);
    // once the retry settles with a correct response, completion proceeds (and fetches article only: this story has no RSS pin)
    await run({ ...bad2, ...rc }, "3-0");
    expect(psql(`select outcome from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${bad2.ing.storyId}' order by seq desc limit 1`)).toBe("qc_text_pass");

    // (b) pinned RSS URL, valid image: ONLY the RSS URL is fetched (no article, no search); original + derivative + exact binding; real sha256
    const rssBytes = await png("#336699");
    const nB = net({ "https://cdn.example/rss-c.png": { body: rssBytes } });
    const i1 = await complete(rssStory.selectionId, nB);
    expect(i1).toMatchObject({ status: "done", bound: 1, skippedNoImage: 0, fetched: true });
    expect(nB.seen).toEqual(["https://cdn.example/rss-c.png"]);
    const st = rssStory.ing.storyId;
    expect(psql(`select source_kind || ',' || sha256 from public.cv_image_assets where story_id='${st}'`)).toBe(`rss,${createHash("sha256").update(rssBytes).digest("hex")}`);
    expect(assets(st)).toBe("1");
    expect(bindings(st)).toBe("1");
    expect(psql(`select count(*) from public.cv_image_derivatives d join public.cv_image_assets a on a.id=d.asset_id where a.story_id='${st}'`)).toBe("1");
    // the derivative bytes stored are really the sha recorded (blob re-hashed in SQL)
    expect(psql(`select count(*) from public.cv_image_derivatives d join public.cv_image_blobs bl on bl.workspace_id=d.workspace_id and bl.sha256=d.sha256 and bl.kind='derivative' join public.cv_image_assets a on a.id=d.asset_id where a.story_id='${st}' and encode(sha256(bl.data),'hex')=d.sha256`)).toBe("1");
    const outcomeOf = (s: string) => psql(`select outcome from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${s}' order by seq desc limit 1`);
    expect(outcomeOf(st)).toBe("qc_pass"); // differentiation round over the pinned set with the image bound; nothing published or activated
    expect(psql(`select count(*) from public.cv_variants where story_id='${st}' and active_revision is not null`)).toBe("0");
    // run again (cache): no fetch at all, nothing duplicated
    const nB2 = net({});
    const i2 = await complete(rssStory.selectionId, nB2).catch((e) => e);
    expect(nB2.seen).toEqual([]);
    expect(assets(st)).toBe("1"); expect(bindings(st)).toBe("1");
    expect(i2).toEqual({ status: "done", bound: 0, skippedNoImage: 0, fetched: false, round: null });

    // (b2) second selection of the SAME story, distinct valid output => revision 2; original + derivative are reused (no fetch), bound to the exact new revision
    const again = await prepare("event-rss-1", "FC Alpha thắng Beta United 2-1.", "https://cdn.example/rss-c.png", "req-event-rss-1-b", 2);
    await run(again, "2-1");
    expect(psql(`select string_agg(revision::text, ',' order by revision) from public.cv_variant_revisions where story_id='${st}'`)).toBe("1,2");
    const nB3 = net({});
    expect(await complete(again.selectionId, nB3)).toMatchObject({ status: "done", bound: 1, fetched: false });
    expect(nB3.seen).toEqual([]);
    expect(assets(st)).toBe("1");
    expect(psql(`select count(*) from public.cv_image_derivatives d join public.cv_image_assets a on a.id=d.asset_id where a.story_id='${st}'`)).toBe("1");
    expect(psql(`select string_agg(b.revision::text, ',' order by b.revision) from public.cv_variant_asset_bindings b join public.cv_variant_revisions r using (variant_id, revision) where r.story_id='${st}'`)).toBe("1,2");

    // (c) invalid RSS (truncated) -> article fallback from the pinned source URL; passed story with null RSS pin also uses article only
    const nC = net({ "https://cdn.example/rss-d.png": { body: rssBytes.subarray(0, 60) }, [`https://example.test/${badRss.key}`]: { type: "text/html", body: html("https://cdn.example/og.png") }, "https://cdn.example/og.png": { body: await png("#aa0000") } });
    expect(await complete(badRss.selectionId, nC)).toMatchObject({ status: "done", bound: 1, fetched: true });
    expect(psql(`select source_kind from public.cv_image_assets where story_id='${badRss.ing.storyId}'`)).toBe("article");
    expect(nC.seen).toEqual(["https://cdn.example/rss-d.png", `https://example.test/${badRss.key}`, "https://cdn.example/og.png"]);

    // (d) separate story, no usable image: transient error writes NOTHING; confirmed no image => durable skipped(no_image), no binding, no asset
    const noImg = await prepare("event-noimg-1", "FC Alpha thắng Beta United 2-1.");
    await run(noImg, "2-1");
    const nT = net({ [`https://example.test/event-noimg-1`]: "throw" });
    expect(await complete(noImg.selectionId, nT)).toEqual({ status: "transient", reason: "acquisition_transient" });
    expect(outcomeOf(noImg.ing.storyId)).toBe("qc_text_pass");
    const nN = net({});
    expect(await complete(noImg.selectionId, nN)).toMatchObject({ status: "done", bound: 0, skippedNoImage: 1, round: null });
    expect(nN.seen).toEqual(["https://example.test/event-noimg-1"]); // article only; no host outside the policy, no search
    expect(psql(`select outcome || ',' || coalesce(reason_code,'') from public.cv_channel_outcomes where channel_id='${ch}' and story_id='${noImg.ing.storyId}' order by seq desc limit 1`)).toBe("skipped,no_image");
    expect(bindings(noImg.ing.storyId)).toBe("0"); expect(assets(noImg.ing.storyId)).toBe("0");

  }, 120_000);
});
