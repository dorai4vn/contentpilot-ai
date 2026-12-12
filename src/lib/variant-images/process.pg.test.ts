import { execFileSync } from "node:child_process";
import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { acquireStoryOriginal } from "./acquire";
import { bindVariantRevision, createRpcImageEngine, persistDerivative, persistOriginal, sha256Hex } from "./process";

/**
 * Real engine-role RPCs on a DISPOSABLE Postgres (psql transport; no service-role). Skipped unless CP06_PG_URL is set
 * (tests/db/concurrency/cp06_image_adapter.sh sets it from TEST_DATABASE_URL when node_modules exist). Never point it at a real database.
 */
const URL_ = process.env.CP06_PG_URL;
if (process.env.CP06_REQUIRE_PG === "1" && !URL_) throw new Error("CP06_REQUIRE_PG=1 but CP06_PG_URL is unset");
const psql = (sql: string) => execFileSync("psql", [URL_!, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1"], { input: sql, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] }).trim();
const lit = (v: unknown): string => typeof v === "string" ? (v.startsWith("\\x") ? `'${v}'::bytea` : `'${v.replace(/'/g, "''")}'`) : typeof v === "number" ? String(v) : `'${JSON.stringify(v).replace(/'/g, "''")}'::jsonb`;
const rpc = async (fn: string, args: Record<string, unknown>) => {
  const call = Object.entries(args).map(([k, v]) => `${k} => ${lit(v)}`).join(", ");
  const out = psql(`set role contentpilot_cp06_engine; select public.${fn}(${call});`).split("\n").filter((l) => l !== "SET").pop() ?? "";
  try { return JSON.parse(out); } catch { return out; }
};
const noise = (w: number, h: number) => { const b = Buffer.alloc(w * h * 3); for (let i = 0; i < b.length; i++) b[i] = (i * 7919 + (i >> 5) + w) & 255; return b; };
const jpeg = (w: number, h: number) => sharp(noise(w, h), { raw: { width: w, height: h, channels: 3 } }).jpeg({ quality: 40 }).toBuffer();
const WS = "c0d10000-0000-0000-0000-000000000001", OWNER = "00000000-0000-0000-0000-0000000c0d11";

describe.skipIf(!URL_)("CP06 image adapter against real engine RPCs (disposable PG)", () => {
  it("RSS -> full decode -> atomic original -> shared derivatives -> exact revision binding; replay, cross-story, corrupt-RSS fallback, Off", async () => {
    const [pv, ph] = ["cp05-2026-12-08", "40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc"];
    const ids = psql(`
insert into auth.users (id,email) values ('${OWNER}','c0d1@example.test');
insert into public.workspaces (id,name,created_by) values ('${WS}','CP06 adapter WS','${OWNER}');
set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false);
select public.create_hub('${WS}','D1 Hub','c0d1-hub') as hub \\gset
select public.create_channel('${WS}', :'hub', 'telegram', 'TG', '-1007000000099') as tg \\gset
select public.create_content_profile('${WS}', :'hub', 'platform', 'telegram', null, null, 'TG preset', true);
select public.create_content_profile_snapshot('${WS}', :'hub', :'tg', '${pv}', '${ph}') as snap \\gset
select public.set_cp06_hub_enabled('${WS}', :'hub', true);
reset role; set role contentpilot_cp06_engine;
select cp06_test.create_canonical_story('${WS}', :'hub', 'adapter-1', 'event-v4', true, null, 'https://example.test/1', 'Alpha beat Beta', 's', '${sha256Hex(Buffer.from("a1"))}') as s1 \\gset
select cp06_test.create_canonical_story('${WS}', :'hub', 'adapter-2', 'event-v4', true, null, 'https://example.test/2', 'Gamma beat Delta', 's', '${sha256Hex(Buffer.from("a2"))}') as s2 \\gset
select cp06_test.pin_rights('${WS}', :'hub', :'s1', 1, true, 'cdn.example');
select cp06_test.pin_rights('${WS}', :'hub', :'s2', 1, true, 'cdn.example');
reset role;
insert into public.cv_selections (id, workspace_id, hub_id, story_id, request_key, snapshot_hash, policy_version, policy_hash, qc_code_version)
values ('c0d10000-0000-0000-0000-0000000000a1','${WS}', :'hub', :'s1', 'rk-adapter', '${sha256Hex(Buffer.from("sel"))}', '${pv}', '${ph}', 'qc-1');
insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id)
values ('${WS}', :'hub', 'c0d10000-0000-0000-0000-0000000000a1', :'s1', :'tg', 'telegram', :'snap');
insert into public.cv_variants (id, workspace_id, hub_id, story_id, channel_id, platform) values ('c0d10000-0000-0000-0000-0000000000b1','${WS}', :'hub', :'s1', :'tg', 'telegram');
insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, rendered_text, segments, content_sha256, qc_code_version)
values ('${WS}', :'hub', 'c0d10000-0000-0000-0000-0000000000b1', 1, :'s1', :'tg', 'c0d10000-0000-0000-0000-0000000000a1', :'snap', 'Noi dung', '[]', '${sha256Hex(Buffer.from("Noi dung"))}', 'qc-1');
select :'hub' || ',' || :'s1' || ',' || :'s2';`).split("\n").pop()!.split(",");
    const [hub, s1, s2] = ids, scope = (storyId: string) => ({ workspaceId: WS, hubId: hub, storyId });
    const e1 = createRpcImageEngine(rpc, scope(s1)), e2 = createRpcImageEngine(rpc, scope(s2));
    const blobs = () => Number(psql("select count(*) from public.cv_image_blobs"));

    // acquisition: corrupt RSS image -> article image (ONE fetch of each; no search configured)
    const good = await jpeg(1600, 900), fetched: string[] = [];
    const fetchImpl = (async (u: string) => { fetched.push(u); const r: Record<string, [string, BodyInit]> = {
      "https://cdn.example/rss.jpg": ["image/jpeg", good.subarray(0, 4000) as unknown as BodyInit], "https://news.example/a": ["text/html", `<meta property="og:image" content="https://cdn.example/og.jpg">`],
      "https://cdn.example/og.jpg": ["image/jpeg", good as unknown as BodyInit] };
      return new Response(r[u][1], { headers: { "content-type": r[u][0] } }); }) as unknown as typeof fetch;
    const acq = await acquireStoryOriginal({ storyId: s1, item: { source: "s", url: "https://news.example/a", title: "Alpha beat Beta", summary: "", publishedAt: 0, imageUrl: "https://cdn.example/rss.jpg" } },
      { fetch: fetchImpl, allowedHosts: ["cdn.example", "news.example"] });
    expect(acq.ok && acq.stage).toBe("article");
    if (!acq.ok) throw new Error("no image");

    const o = await persistOriginal(e1, { data: acq.data, prov: acq.prov });
    expect(o.sha256).toBe(sha256Hex(good));
    const tg = await persistDerivative(e1, o, "telegram_photo"), dc = await persistDerivative(e1, o, "discord_image"); // second spec reuses the stored original: no new fetch
    expect(fetched.filter((u) => u.endsWith("og.jpg"))).toHaveLength(1);
    await bindVariantRevision(e1, o, "telegram_photo", "c0d10000-0000-0000-0000-0000000000b1", 1);
    expect(psql(`select count(*) from public.cv_image_assets where story_id='${s1}'`)).toBe("1");
    expect(psql(`select count(*) from public.cv_image_derivatives where asset_id='${o.assetId}'`)).toBe("2");
    expect(psql(`select asset_id || ':' || spec_key from public.cv_variant_asset_bindings where variant_id='c0d10000-0000-0000-0000-0000000000b1' and revision=1`)).toBe(`${o.assetId}:telegram_photo`);
    expect(psql(`select sha256 from public.cv_image_derivatives where id='${tg.derivativeId}'`)).toBe(tg.sha256);
    expect(dc.derivativeId).not.toBe(tg.derivativeId);
    expect(psql(`select rights_status || ':' || (rights_evidence->>'basis') from public.cv_image_assets where id='${o.assetId}'`)).toBe("publisher_feed:publisher_feed");

    // replay = same ids, no new blobs
    const n0 = blobs();
    expect((await persistOriginal(e1, { data: acq.data, prov: acq.prov })).assetId).toBe(o.assetId);
    expect((await persistDerivative(e1, o, "telegram_photo")).derivativeId).toBe(tg.derivativeId);
    expect(blobs()).toBe(n0);

    // cross-story: the same bytes for story 2 are refused and leave no orphan blob; a different original for story 1 is a conflict
    await expect(persistOriginal(e2, { data: acq.data, prov: acq.prov })).rejects.toThrow(/cross_story_reuse|CP602/);
    await expect(persistOriginal(e1, { data: await jpeg(1200, 800), prov: acq.prov })).rejects.toThrow(/idempotency_conflict|CP602/);
    expect(blobs()).toBe(n0);

    // Off: no new image work
    psql(`set role authenticated; select set_config('request.jwt.claim.sub','${OWNER}',false); select public.set_cp06_hub_enabled('${WS}','${hub}',false);`);
    await expect(persistOriginal(e2, { data: await jpeg(1000, 700), prov: acq.prov })).rejects.toThrow(/CP601|disabled|Off/i);
    expect(blobs()).toBe(n0);
  }, 120_000);
});
