/**
 * CP02 Newsroom against a LOCAL Supabase stack: real Auth, PostgREST (nested status embeds), RLS and the
 * thumbnail route. createClient() is replaced by the acting user's supabase-js client (anonymous = no session).
 * Superuser SQL on the LOCAL database seeds rows that the app itself never writes (worker output, old timestamps).
 */
import { AsyncLocalStorage } from "node:async_hooks";
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";

import { createClient as createSupabaseClient, type SupabaseClient } from "@supabase/supabase-js";
import sharp from "sharp";
import { beforeAll, describe, expect, it, vi } from "vitest";

import { assertLocalTarget } from "./local-target";

const target = assertLocalTarget(process.env);

vi.mock("server-only", () => ({}));
const hoisted = vi.hoisted(() => ({ store: null as null | { getStore(): unknown } }));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => {
    const client = hoisted.store?.getStore();
    if (!client) throw new Error("no acting user in this async context");
    return client;
  },
}));

import { GET as thumbGet } from "@/app/api/sports-news/thumb/[postId]/route";
import { listNewsroom } from "@/app/w/_lib/football-news";
import { parseNewsroomQuery } from "@/lib/sports-news/newsroom-query";

type Client = SupabaseClient;
type TestUser = { id: string; client: Client };
const als = new AsyncLocalStorage<Client>();
hoisted.store = als;
const stamp = Date.now();
const as = <T>(user: { client: Client }, fn: () => Promise<T>): Promise<T> => als.run(user.client, fn);
const newClient = () => createSupabaseClient(target.supabaseUrl, target.supabaseKey, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });

async function signUp(label: string): Promise<TestUser> {
  const client = newClient();
  const { data, error } = await client.auth.signUp({ email: `it-news-${label}-${stamp}@example.test`, password: "integration-password-123" });
  if (error || !data.user || !data.session) throw new Error(`sign-up failed for ${label}`);
  return { id: data.user.id, client };
}
function psql(query: string): string {
  return execFileSync("psql", [target.dbUrl, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1"], { input: query, encoding: "utf8", maxBuffer: 64 * 1024 * 1024 }).trim();
}
const q = (params: Record<string, string> = {}) => parseNewsroomQuery(params).query;
const list = (user: { client: Client }, workspace: string, params: Record<string, string> = {}, project: string | null = null) =>
  as(user, () => listNewsroom(workspace, q(params), { projectId: project }));

const W1 = randomUUID(), W2 = randomUUID(), P1 = randomUUID(), P2 = randomUUID(), DEST = randomUUID();
const hex = (n: number) => n.toString(16).padStart(64, "0");
const TIE = "2026-11-20T10:00:00+00";
let owner: TestUser, outsider: TestUser;
const ids = { pending: "", approved: "", rejected: "", cancelled: "", sentFailedBoth: "", sent: "", failed: "", none: "", expired: "", manyReq: "", img: "", noImg: "", w2img: "" };
const sources = ["bongda24h.vn", "tuoitre.vn", "thanhnien.vn"];

beforeAll(async () => {
  [owner, outsider] = await Promise.all([signUp("owner"), signUp("outsider")]);
  const png = (await sharp({ create: { width: 640, height: 480, channels: 3, background: { r: 20, g: 120, b: 60 } } }).png().toBuffer()).toString("base64");
  const post = (name: string) => { const id = randomUUID(); (ids as Record<string, string>)[name] = id; return id; };
  // 1) tenants/projects via the app's own API (RLS), the rest via local superuser SQL.
  for (const [u, w, p] of [[owner, W1, P1], [outsider, W2, P2]] as const) {
    const a = await u.client.from("workspaces").insert({ id: w, name: `IT news ${w.slice(0, 4)}` });
    if (a.error) throw new Error("workspace");
    const b = await u.client.from("content_projects").insert({ id: p, workspace_id: w, name: "Football HUB" });
    if (b.error) throw new Error("project");
  }
  const named = ["pending", "approved", "rejected", "cancelled", "sentFailedBoth", "sent", "failed", "none", "expired", "manyReq", "img", "noImg"];
  const rows: string[] = [], posts: string[] = [];
  named.forEach((n, i) => {
    const id = post(n);
    posts.push(`('${id}','${W1}','${P1}','Bài ${n}','')`);
    rows.push(`('${W1}','${P1}','https://${sources[i % 3]}/named-${n}.htm','${hex(100 + i)}',${5 + (i % 5)},'${id}',${n === "noImg" ? "null" : `'${png}'`},now() - interval '${i + 1} hours','{"title":"Tin ${n}","reason":"r"}'::jsonb)`);
  });
  // 60 rows sharing one created_at AND several scores => ordering depends on the primary-key tie-breaker.
  for (let i = 0; i < 60; i++) {
    const id = randomUUID();
    posts.push(`('${id}','${W1}','${P1}','Tie ${i}','')`);
    rows.push(`('${W1}','${P1}','https://${sources[i % 3]}/tie-${i}.htm','${hex(1000 + i)}',${6 + (i % 3)},'${id}','${png}','${TIE}','{"title":"Tie ${i}"}'::jsonb)`);
  }
  // 25 rows with ~1000-char URLs (batch URL chunking).
  for (let i = 0; i < 25; i++) {
    const id = randomUUID();
    posts.push(`('${id}','${W1}','${P1}','Long ${i}','')`);
    rows.push(`('${W1}','${P1}','https://tuoitre.vn/long-${i}-${"x".repeat(990)}','${hex(2000 + i)}',9.${i % 10},'${id}','${png}',now() - interval '1 day','{"title":"Long ${i}"}'::jsonb)`);
  }
  const w2 = post("w2img");
  posts.push(`('${w2}','${W2}','${P2}','W2 post','')`);
  rows.push(`('${W2}','${P2}','https://tuoitre.vn/w2.htm','${hex(5)}',9,'${w2}','${png}',now(),'{"title":"W2"}'::jsonb)`);

  psql(`set session_replication_role = replica;
    insert into public.content_posts (id, workspace_id, project_id, title, body) values ${posts.join(",")};
    insert into public.sports_news_items (workspace_id, project_id, source_url, headline_key, score, post_id, image_base64, created_at, assessment) values ${rows.join(",")};
    update public.sports_news_items set event_key = '${hex(777)}' where post_id = '${ids.manyReq}';
    insert into public.publishing_destinations (id, workspace_id, kind, name, target_ref) values ('${DEST}','${W1}','telegram','D','-100123456789');`);
  const req = (post: string, status: string, expiresIn: string) => `(gen_random_uuid(),'${W1}','${post}',1,'${status}','user','${DEST}', now() - interval '1 day', now() - interval '1 day' + interval '7 days'${expiresIn ? ` + interval '${expiresIn}'` : ""}, ${status === "pending" ? "null" : "now()"}, ${status === "cancelled" ? "'withdrawn'" : "null"})`;
  // expires_at is constrained to requested_at + 7 days, so "expired" = requested 8 days ago.
  psql(`set session_replication_role = replica;
    insert into public.content_publish_requests (id, workspace_id, post_id, post_version, status, request_source, destination_id, requested_at, expires_at, decided_at, cancel_reason) values
      ${req(ids.pending, "pending", "")}, ${req(ids.approved, "approved", "")}, ${req(ids.rejected, "rejected", "")}, ${req(ids.cancelled, "cancelled", "")},
      ${req(ids.sentFailedBoth, "approved", "")}, ${req(ids.sent, "approved", "")}, ${req(ids.failed, "approved", "")},
      (gen_random_uuid(),'${W1}','${ids.expired}',1,'pending','user','${DEST}', now() - interval '8 days', now() - interval '1 day', null, null);
    insert into public.content_publish_requests (id, workspace_id, post_id, post_version, status, request_source, destination_id, requested_at, expires_at, decided_at)
      select gen_random_uuid(),'${W1}','${ids.manyReq}', g, 'rejected','user','${DEST}', now() - interval '1 day', now() + interval '6 days', now() from generate_series(1, 520) g;
    -- Two requests on the same post both matching the status filter must not duplicate the row.
    insert into public.content_publish_requests (id, workspace_id, post_id, post_version, status, request_source, destination_id, requested_at, expires_at, decided_at)
      select gen_random_uuid(),'${W1}','${ids.rejected}', g, 'rejected','user','${DEST}', now() - interval '1 day', now() + interval '6 days', now() from generate_series(2, 3) g;
    insert into public.publish_deliveries (workspace_id, request_id, destination_id, post_id, post_version, status, idempotency_key, completed_at)
      select workspace_id, id, destination_id, post_id, 1, case when post_id = '${ids.failed}' then 'failed' else 'succeeded' end, 'it-' || id, now()
      from public.content_publish_requests where post_id in ('${ids.sent}','${ids.failed}','${ids.sentFailedBoth}') and post_version = 1;
    insert into public.publish_deliveries (workspace_id, request_id, destination_id, post_id, post_version, status, idempotency_key, completed_at)
      select workspace_id, id, destination_id, post_id, 1, 'failed', 'it-f-' || id, now() from public.content_publish_requests where post_id = '${ids.sentFailedBoth}' and post_version = 2;`.replace(/ post_version = 2;$/, " false;"));
  // dedup: 3 identical-timestamp decisions for the "none" post's URL, 210 for manyReq's event key.
  psql(`set session_replication_role = replica;
    insert into public.sports_news_event_matches (workspace_id, project_id, source_url, headline_key, decision, event_key, matched_event_key, reasons, evidence, created_at)
      select '${W1}','${P1}','https://dup.example/tie-' || g, '${hex(3000)}' , case when g % 2 = 0 then 'follow_up' else 'duplicate' end, '${hex(4000)}', null,'[{"code":"same_team_pair"}]','{}','${TIE}'
      from generate_series(1, 3) g;
    update public.sports_news_event_matches set source_url = 'https://tuoitre.vn/named-none.htm', headline_key = lpad(to_hex(3000 + (random() * 1000000)::int), 64, '0') where source_url like 'https://dup.example/tie-%' and decision = 'follow_up' and false;
    insert into public.sports_news_event_matches (workspace_id, project_id, source_url, headline_key, decision, event_key, matched_event_key, reasons, evidence, created_at)
      select '${W1}','${P1}','https://dup.example/many-' || g, lpad(to_hex(g + 10000), 64, '0'), 'duplicate', lpad(to_hex(g + 20000), 64, '0'), '${hex(777)}','[{"code":"same_event_key"}]','{}', now() - g * interval '1 minute'
      from generate_series(1, 210) g;`);
});

const titles = (page: { rows: { title: string }[] }) => page.rows.map((r) => r.title);

describe("status filters on real PostgREST (nested embeds)", () => {
  const only = async (status: string) => titles(await list(owner, W1, { status })).filter((t) => !t.startsWith("Tie") && !t.startsWith("Long"));
  it("pending excludes expired pending requests", async () => expect(await only("pending")).toEqual(["Tin pending"]));
  it("approved", async () => expect(await only("approved")).toEqual(expect.arrayContaining(["Tin approved", "Tin sent", "Tin failed", "Tin sentFailedBoth"])));
  it("rejected returns a post once even with several rejected requests", async () => {
    const t = await only("rejected");
    expect(t.filter((x) => x === "Tin rejected")).toHaveLength(1);
    expect(t).toContain("Tin manyReq");
  });
  it("cancelled", async () => expect(await only("cancelled")).toEqual(["Tin cancelled"]));
  it("sent = succeeded delivery", async () => expect(await only("sent")).toEqual(expect.arrayContaining(["Tin sent", "Tin sentFailedBoth"])));
  it("failed = failed delivery", async () => expect(await only("failed")).toEqual(["Tin failed"]));
  it("every row's badges agree with the filter used", async () => {
    for (const status of ["pending", "approved", "rejected", "cancelled", "sent", "failed"]) {
      const page = await list(owner, W1, { status });
      for (const r of page.rows.filter((x) => x.publicationComplete)) expect(r.publication.map((b) => b.key), `${status} ${r.title}`).toContain(status);
    }
  });
});

describe("pagination and ordering", () => {
  it("walks identical-timestamp rows without gaps or duplicates and matches the database's key order", async () => {
    const seen: string[] = [];
    for (let page = 1; page <= 4; page++) {
      const r = await list(owner, W1, { page: String(page), from: "2026-11-20", to: "2026-11-20" });
      seen.push(...r.rows.map((x) => x.source_url));
      if (!r.hasNext) break;
    }
    expect(seen).toHaveLength(60);
    expect(new Set(seen).size).toBe(60);
    const expected = psql(`select source_url from public.sports_news_items where workspace_id='${W1}' and created_at >= '2026-11-20T00:00:00+04' and created_at < '2026-11-21T00:00:00+04' order by created_at desc, project_id desc, source_url desc`).split("\n");
    expect(seen).toEqual(expected); // exactly the database's total order, page after page
  });
  it("is stable across repeated reads (same page twice)", async () => {
    const a = await list(owner, W1, { page: "2", sort: "score" }), b = await list(owner, W1, { page: "2", sort: "score" });
    expect(a.rows.map((r) => r.source_url)).toEqual(b.rows.map((r) => r.source_url));
  });
  it("score sort is non-increasing", async () => {
    const r = await list(owner, W1, { sort: "score" });
    const s = r.rows.map((x) => x.score);
    expect(s).toEqual([...s].sort((x, y) => y - x));
  });
  it("project scope returns the same rows as workspace scope for the football project", async () => {
    const a = await list(owner, W1, {}), b = await list(owner, W1, {}, P1);
    expect(b.rows.map((r) => r.source_url)).toEqual(a.rows.map((r) => r.source_url));
    expect((await list(owner, W1, {}, P2)).rows).toHaveLength(0);
  });
});

describe("batch truncation is never shown as complete", () => {
  it("flags publication as incomplete when a post has more requests than the batch cap", async () => {
    const r = await list(owner, W1, { q: "manyReq" });
    expect(r.rows).toHaveLength(1);
    expect(r.rows[0].publicationComplete).toBe(false);
    expect(r.rows[0].dedupComplete).toBe(false);
    expect(r.rows[0].dedupTotal).toBeGreaterThan(0);
    expect(r.rows[0].dedup.length).toBeLessThanOrEqual(5);
  });
  it("complete rows stay complete", async () => {
    const r = await list(owner, W1, { q: "Tin pending" });
    expect(r.rows[0].publicationComplete).toBe(true);
    expect(r.rows[0].publication.map((b) => b.key)).toEqual(["pending"]);
  });
  it("25 rows with ~1000-char URLs still load (chunked dedup lookup)", async () => {
    const long = await list(owner, W1, { q: "Long" });
    expect(long.rows).toHaveLength(25);
  });
});

describe("tenant isolation and thumbnails", () => {
  const call = (user: { client: Client }, post: string, headers: Record<string, string> = {}) =>
    as(user, () => thumbGet(new Request(`http://localhost/api/sports-news/thumb/${post}`, { headers }), { params: Promise.resolve({ postId: post }) } as never));
  it("another workspace sees none of W1's rows", async () => {
    expect((await list(outsider, W1, {})).rows).toHaveLength(0);
    expect((await list(outsider, W2, {})).rows).toHaveLength(1);
  });
  it("member gets a small JPEG with revalidating cache headers", async () => {
    const res = await call(owner, ids.img);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("image/jpeg");
    expect(res.headers.get("cache-control")).toBe("private, no-cache");
    const bytes = Buffer.from(await res.arrayBuffer());
    expect(bytes.length).toBeLessThan(10_000);
    const meta = await sharp(bytes).metadata();
    expect([meta.width, meta.height]).toEqual([96, 96]);
  });
  it("revalidation returns 304 for a member and 404 (not 304) once the caller lost access", async () => {
    const etag = (await call(owner, ids.img)).headers.get("etag")!;
    expect((await call(owner, ids.img, { "if-none-match": etag })).status).toBe(304);
    expect((await call(outsider, ids.img, { "if-none-match": etag })).status).toBe(404);
    const anon = { client: newClient() }; // logged out: no session
    expect((await call(anon, ids.img, { "if-none-match": etag })).status).toBe(404);
    expect((await call(anon, ids.img)).status).toBe(404);
  });
  it("cross-workspace and missing-image requests are denied", async () => {
    expect((await call(outsider, ids.img)).status).toBe(404);
    expect((await call(owner, ids.w2img)).status).toBe(404);
    expect((await call(owner, ids.noImg)).status).toBe(404);
    expect((await call(owner, "not-a-uuid")).status).toBe(404);
  });
});
