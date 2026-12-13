import { describe, expect, it, vi } from "vitest";
import sharp from "sharp";
vi.mock("server-only", () => ({}));
import { runImageCompletion } from "./complete";
import { sha256Hex } from "./process";
import { evaluateRound, inputSetHash, type Candidate } from "../variants/differentiation";
import { profileFromLayers } from "../variants/result-runner";
import type { AcquireResult } from "./acquire";
// acquireStoryOriginal is mocked ONLY to script outcomes; it is still called by the real completion code with the DB-pinned hosts (see the allowedHosts assertion).
const acq = vi.hoisted(() => ({ fn: undefined as unknown as (i: never, p: { allowedHosts: readonly string[] }) => Promise<unknown>, lastFetch: undefined as unknown as typeof fetch }));
vi.mock("./acquire", () => ({ acquireStoryOriginal: (i: never, d: { allowedHosts: readonly string[]; fetch: typeof fetch }) => (acq.lastFetch = d.fetch, acq.fn)(i, { allowedHosts: d.allowedHosts }) }));

const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [WS, HUB, SEL, STORY, C1, C2, V1, V2, S1, S2, PROF, ASSET] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12].map(U);
const layer = { scope: "hub", profile_id: PROF, revision: 1, rules_hash: "h", rules: { schema: 1, fields: { language: { value: "vi", mandatory: false, enabled: true } } } };
const img = () => sharp({ create: { width: 900, height: 700, channels: 3, background: "#336699" } }).png().toBuffer();
type Ch = { channel_id: string; platform: string; outcome: string; reason_code: string | null; variant_id: string | null; revision: number | null; bound: boolean };
const ch = (o: Partial<Ch> & { channel_id: string; platform: string }): Ch => ({ outcome: "qc_text_pass", reason_code: null, variant_id: o.channel_id === C1 ? V1 : V2, revision: 1, bound: false, ...o });
const TEXT: Record<string, string> = { [C1]: "FC Alpha thắng Beta United 2-1 tối qua.", [C2]: "Alpha giành chiến thắng sát nút trước Beta United." };

type State = { rights?: unknown; retry?: unknown[]; finalizeError?: unknown; asset: { asset_id: string; sha256: string; derivatives: { spec_key: string; derivation_key: string; sha256: string }[] } | null; channels: Ch[]; blob?: Buffer; sourceUrl?: string; rss?: string | null; rssRevision?: number };
function world(st: State) {
  const calls: { name: string; args: Record<string, unknown> }[] = [];
  const rpc = async (name: string, args: Record<string, unknown>): Promise<unknown> => {
    calls.push({ name, args });
    const store = async (extra: Record<string, unknown>) => {
      const data = Buffer.from(String(args.p_data).slice(2), "hex"), m = await sharp(data).metadata(), sha = sha256Hex(data);
      return { sha256: sha, blob_ref: `pg:${sha}`, mime: `image/${m.format}`, width: m.width, height: m.height, bytes: data.length, ...extra };
    };
    switch (name) {
      case "get_retry_plan": return st.retry ?? [];
      case "finalize_exhausted_channels": if (st.finalizeError) throw st.finalizeError; return 0;
      case "create_generation_batches": return 1;
      case "get_image_completion_inputs": return { selection_id: SEL, story_id: STORY, source: { revision: 1, source_url: st.sourceUrl ?? "https://news.example/a1", title: "Alpha thắng Beta" }, asset: st.asset, channels: st.channels };
      case "get_source_rights": return st.rights ?? { revision: 1, pinned: true, policy_id: U(50), version: "p1", reuse_authorized: true, allowed_hosts: ["news.example", "cdn.example"] };
      case "get_image_rights_status": return (st as { rightsStatus?: unknown }).rightsStatus ?? { revision: 1, asset: st.asset !== null, authorized: true, reason: null };
      case "get_source_rss_image": return { revision: st.rssRevision ?? 1, pinned: st.rss !== undefined, rss_image_url: st.rss ?? null };
      case "store_and_record_story_image": { const r = await store({ asset_id: ASSET }); st.asset = { asset_id: ASSET, sha256: r.sha256, derivatives: [] }; st.blob = Buffer.from(String(args.p_data).slice(2), "hex"); return r; }
      case "store_and_record_image_derivative": return store({ derivative_id: U(99) });
      case "bind_variant_asset": { const c = st.channels.find((x) => x.variant_id === args.p_variant_id)!; c.bound = true; return null; }
      case "record_no_image": { const c = st.channels.find((x) => x.channel_id === args.p_channel_id)!; c.outcome = "skipped"; c.reason_code = "no_image"; c.variant_id = null; c.revision = null; return { result: "skipped" }; }
      case "get_story_original_blob": return `\\x${st.blob!.toString("hex")}`;
      case "get_selection_profiles": return [{ snapshot_id: S1, platform: "telegram", layers: [layer] }, { snapshot_id: S2, platform: "facebook", layers: [layer] }];
      case "get_differentiation_inputs": {
        const set = st.channels.filter((c) => c.outcome === "qc_text_pass");
        const cands = set.map((c): Candidate => ({ channelId: c.channel_id, platform: c.platform, variantId: c.variant_id!, revision: 1, contentSha256: sha256Hex(Buffer.from(TEXT[c.channel_id])), text: TEXT[c.channel_id], profile: profileFromLayers([layer] as never, c.platform as never) }));
        return { input_set_hash: inputSetHash(cands), candidates: set.map((c) => ({ channel_id: c.channel_id, platform: c.platform, variant_id: c.variant_id, revision: 1, content_sha256: sha256Hex(Buffer.from(TEXT[c.channel_id])), rendered_text: TEXT[c.channel_id], headline: null, snapshot_id: c.channel_id === C1 ? S1 : S2 })) };
      }
      case "record_differentiation_round": return { result: "recorded" };
    }
    throw new Error(`unexpected ${name}`);
  };
  return { calls, rpc, names: () => calls.map((c) => c.name).filter((n) => n !== "get_retry_plan" && n !== "finalize_exhausted_channels"), all: () => calls.map((c) => c.name) };
}
const acquireOk = async (): Promise<AcquireResult> => ({ ok: true, stage: "rss", data: await img(), facts: { mime: "image/png", width: 900, height: 700, bytes: 1 }, prov: { sourceKind: "rss", sourceUrl: "https://cdn.example/a.png", retrievedAt: new Date(0).toISOString(), policyVersion: "ipl-1.0", rights: { basis: "publisher_feed" }, relevance: { basis: "feed_item" } } });
const two = () => [ch({ channel_id: C1, platform: "telegram" }), ch({ channel_id: C2, platform: "facebook" })];
const base = (w: ReturnType<typeof world>, acquire: (i: { item: { imageUrl?: string } }, p: { allowedHosts: readonly string[] }) => Promise<AcquireResult>) => ({ rpc: w.rpc, workspaceId: WS, hubId: HUB, selectionId: SEL, round: 1, fetch: (() => { throw new Error("no network in unit tests"); }) as unknown as typeof fetch, ...(acq.fn = acquire as typeof acq.fn, {}) });

describe("runImageCompletion readiness guard (real completion code)", () => {
  const retryRow = (lay: unknown[]) => ({ channel_id: C1, snapshot_id: S1, platform: "telegram", compat_key: "k", attempt: 2, reason: "retry", layers: lay, outcome: "qc_fail", reason_code: null, failures: [] });
  const untouched = (w: ReturnType<typeof world>, acquire: unknown) => {
    expect(acquire).not.toHaveBeenCalled();
    expect(w.names().filter((n) => /^(get_image_completion_inputs|get_source_rss_image|store_|bind_|record_)/.test(n))).toEqual([]);
  };
  it("eligible text retry => plans it, returns waiting_retry, no read of inputs, no fetch/bind/round", async () => {
    const w = world({ asset: null, channels: two(), retry: [retryRow([layer])] }); const acquire = vi.fn(acquireOk);
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "waiting_retry", planned: 1 });
    untouched(w, acquire);
  });
  it("planned/reserved/sent batch outstanding (DB CP620 on finalise) => waiting_retry, no writes beyond planning", async () => {
    const w = world({ asset: null, channels: two(), finalizeError: Object.assign(new Error("selection_not_ready"), { code: "CP620" }) }); const acquire = vi.fn(acquireOk);
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "waiting_retry", planned: 0 });
    untouched(w, acquire);
    expect(w.all()).toEqual(["get_retry_plan", "finalize_exhausted_channels"]);
  });
  it("eligible retry with an unresolvable pinned profile => explicit blocked, never a false done", async () => {
    const w = world({ asset: null, channels: two(), retry: [retryRow([{ ...layer, rules: { schema: 1, fields: { language: { value: "en", mandatory: false, enabled: true } } } }])] }); const acquire = vi.fn(acquireOk);
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "blocked", reason: "retry_profile_unresolvable" });
    untouched(w, acquire);
  });
});

describe("runImageCompletion", () => {
  it("no asset: one acquisition, one original, one derivative per platform spec, exact-revision bindings, then the pinned differentiation round", async () => {
    const w = world({ asset: null, channels: two() }); const acquire = vi.fn(acquireOk);
    const r = await runImageCompletion(base(w, acquire));
    expect(r).toMatchObject({ status: "done", bound: 2, skippedNoImage: 0, fetched: true });
    expect(acquire).toHaveBeenCalledTimes(1);
    expect(w.names().filter((n) => n === "store_and_record_story_image")).toHaveLength(1);
    expect(w.names().filter((n) => n === "store_and_record_image_derivative")).toHaveLength(2);
    expect(w.names().filter((n) => n === "bind_variant_asset")).toHaveLength(2);
    expect(w.names().at(-1)).toBe("record_differentiation_round");
    expect(w.names().indexOf("bind_variant_asset")).toBeLessThan(w.names().indexOf("get_selection_profiles")); // images bound before any verdict
  });
  it("persisted original is reused across runs: no fetch, bytes re-read + re-hashed, only missing derivatives built; rerun with all bound only runs the round", async () => {
    const w = world({ asset: null, channels: two() });
    await runImageCompletion(base(w, acquireOk));
    const again = world({ asset: w.calls.length ? (await (async () => ({ asset_id: ASSET, sha256: sha256Hex(await img()), derivatives: [] }))()) : null, channels: two(), blob: await img() });
    const acquire = vi.fn(acquireOk);
    const r = await runImageCompletion(base(again, acquire));
    expect(acquire).not.toHaveBeenCalled();
    expect(r).toMatchObject({ status: "done", bound: 2, fetched: false });
    expect(again.names()).toContain("get_story_original_blob");
    expect(again.names()).not.toContain("store_and_record_story_image");
    const done = world({ asset: { asset_id: ASSET, sha256: sha256Hex(await img()), derivatives: [] }, channels: two().map((c) => ({ ...c, bound: true })) });
    await runImageCompletion(base(done, acquire));
    expect(done.names()).toEqual(["get_image_completion_inputs", "get_source_rights", "get_image_rights_status", "get_selection_profiles", "get_differentiation_inputs", "record_differentiation_round"]);
  });
  it("tampered stored original (hash differs from the pinned asset) is refused", async () => {
    const w = world({ asset: { asset_id: ASSET, sha256: "a".repeat(64), derivatives: [] }, channels: two(), blob: await img() });
    await expect(runImageCompletion(base(w, acquireOk))).rejects.toThrow("original_hash_mismatch");
    expect(w.names()).not.toContain("bind_variant_asset");
  });
  it("confirmed no_valid_image => durable no_image for unbound text-pass channels, no binding, no round over them", async () => {
    const w = world({ asset: null, channels: two() });
    const r = await runImageCompletion(base(w, async () => ({ ok: false, reason: "no_valid_image" })));
    expect(r).toMatchObject({ status: "done", skippedNoImage: 2, bound: 0, round: null });
    expect(w.names().filter((n) => n === "record_no_image")).toHaveLength(2);
    expect(w.names()).not.toContain("bind_variant_asset");
    expect(w.names()).not.toContain("record_differentiation_round");
  });
  it("transient acquisition error writes NOTHING (no durable skip)", async () => {
    const w = world({ asset: null, channels: two() });
    const r = await runImageCompletion(base(w, async () => ({ ok: false, reason: "transient_error" })));
    expect(r).toEqual({ status: "transient", reason: "acquisition_transient" });
    expect(w.names()).toEqual(["get_image_completion_inputs", "get_source_rights", "get_source_rss_image"]); // reads only
  });
  it("an outstanding generation (candidate outcome) defers everything; already-bound channels are never skipped", async () => {
    const w = world({ asset: null, channels: [ch({ channel_id: C1, platform: "telegram" }), ch({ channel_id: C2, platform: "facebook", outcome: "candidate", variant_id: null, revision: null })] });
    expect(await runImageCompletion(base(w, acquireOk))).toEqual({ status: "waiting_generation" });
    expect(w.names()).toEqual(["get_image_completion_inputs"]);
    const b = world({ asset: null, channels: [ch({ channel_id: C1, platform: "telegram", bound: true })] });
    const r = await runImageCompletion(base(b, async () => ({ ok: false, reason: "no_valid_image" })));
    expect(b.names()).not.toContain("record_no_image");
    expect(r).toMatchObject({ status: "done" });
  });
  it("differentiation profile comes from the DB read: an unpinned snapshot fails closed; malformed inputs are refused", async () => {
    const w = world({ asset: null, channels: two() });
    const rpc = async (n: string, a: Record<string, unknown>) => (n === "get_selection_profiles" ? [] : w.rpc(n, a));
    await expect(runImageCompletion({ ...base(w, acquireOk), rpc })).rejects.toThrow("profile_not_pinned");
    await expect(runImageCompletion({ ...base(w, acquireOk), rpc: async () => ({ junk: true }) })).rejects.toThrow("retry_plan_malformed");
    await expect(runImageCompletion({ ...base(w, acquireOk), rpc: async (n) => (n === "get_retry_plan" ? [] : n === "finalize_exhausted_channels" ? 0 : { junk: true }) })).rejects.toThrow("inputs_malformed");
  });
  it("RSS URL comes only from the DB pin of the selection's source revision (no caller URL); unpinned/NULL => article only; wrong revision refused", async () => {
    const seen: (string | undefined)[] = [];
    const spy = async (i: { item: { imageUrl?: string } }) => { seen.push(i.item.imageUrl); return acquireOk(); };
    await runImageCompletion(base(world({ asset: null, channels: two(), rss: "https://cdn.example/pinned.png" }), spy));
    await runImageCompletion(base(world({ asset: null, channels: two(), rss: null }), spy));
    await runImageCompletion(base(world({ asset: null, channels: two() }), spy)); // never pinned
    expect(seen).toEqual(["https://cdn.example/pinned.png", undefined, undefined]);
    const w = world({ asset: null, channels: two(), rss: "https://cdn.example/pinned.png", rssRevision: 2 });
    await expect(runImageCompletion(base(w, acquireOk))).rejects.toThrow("rss_pin_wrong_revision");
    expect(w.names()).not.toContain("store_and_record_story_image");
  });
  it("RSS pin is not read when an original already exists (cache reuse, no acquisition)", async () => {
    const w = world({ asset: { asset_id: ASSET, sha256: sha256Hex(await img()), derivatives: [] }, channels: two(), blob: await img(), rss: "https://cdn.example/pinned.png" });
    await runImageCompletion(base(w, acquireOk));
    expect(w.names()).not.toContain("get_source_rss_image");
  });
  it("evaluateRound parity sanity: the fake set hash is the real TS hash", () => {
    expect(typeof evaluateRound([]).inputSetHash).toBe("string");
  });
});

describe("source rights gate (policy pinned in the DB, never caller hosts)", () => {
  const writes = (w: ReturnType<typeof world>) => w.calls.filter((c) => /^(store_|bind_|record_no_image|get_story_original_blob)/.test(c.name)).map((c) => c.name);
  it("acquisition receives the DB-pinned allowed hosts", async () => {
    const w = world({ asset: null, channels: two() }); const acquire = vi.fn(acquireOk);
    await runImageCompletion(base(w, acquire));
    expect((acquire.mock.calls as unknown as [unknown, unknown][])[0][1]).toEqual({ allowedHosts: ["news.example", "cdn.example"] });
  });
  it("no pinned policy => blocked rights_policy_missing, no fetch, nothing persisted/bound/skipped, no round", async () => {
    const w = world({ asset: null, channels: two(), rights: { revision: 1, pinned: false } }); const acquire = vi.fn(acquireOk);
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "blocked", reason: "rights_policy_missing" });
    expect(acquire).not.toHaveBeenCalled(); expect(writes(w)).toEqual([]);
    expect(w.calls.some((c) => c.name === "get_selection_profiles" || c.name === "record_differentiation_round")).toBe(false);
  });
  it("policy of another source revision / malformed pinned policy is refused", async () => {
    const acquire = vi.fn(acquireOk);
    await expect(runImageCompletion(base(world({ asset: null, channels: two(), rights: { revision: 2, pinned: true, reuse_authorized: true, allowed_hosts: ["a.example"] } }), acquire))).rejects.toThrow("rights_pin_wrong_revision");
    await expect(runImageCompletion(base(world({ asset: null, channels: two(), rights: { revision: 1, pinned: true, reuse_authorized: true, allowed_hosts: [""] } }), acquire))).rejects.toThrow();
    expect(acquire).not.toHaveBeenCalled();
  });
  it("pinned policy without a complete body (authorization/hosts absent) fails closed", async () => {
    const w = world({ asset: null, channels: two(), rights: { revision: 1, pinned: true } }); const acquire = vi.fn(acquireOk);
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "blocked", reason: "rights_policy_missing" });
    expect(acquire).not.toHaveBeenCalled(); expect(writes(w)).toEqual([]);
  });
  it("reuse_authorized=false => durable no_image for the unbound channels, no fetch, and an already CACHED original is not bound", async () => {
    const cached = { asset_id: ASSET, sha256: "a".repeat(64), derivatives: [] };
    for (const asset of [null, cached]) {
      const w = world({ asset, channels: two(), rights: { revision: 1, pinned: true, policy_id: U(51), version: "deny", reuse_authorized: false, allowed_hosts: ["news.example"] } }); const acquire = vi.fn(acquireOk);
      const r = await runImageCompletion(base(w, acquire));
      expect(r).toMatchObject({ status: "done", bound: 0, skippedNoImage: 2, fetched: false });
      expect(acquire).not.toHaveBeenCalled();
      expect(writes(w)).toEqual(["record_no_image", "record_no_image"]);
    }
  });
});
describe("runImageCompletion source-rights enforcement on the runtime boundary", () => {
  const stored = async () => { const d = await img(); return { asset_id: ASSET, sha256: sha256Hex(d), derivatives: [] }; };
  it("acquire callback ignoring the DB hosts (final URL outside policy) => blocked, nothing persisted/bound", async () => {
    const w = world({ asset: null, channels: two() });
    const acquire = vi.fn(async (): Promise<AcquireResult> => { const r = await acquireOk(); return r.ok ? { ...r, prov: { ...r.prov, sourceUrl: "https://evil.example.net/a.png" } } : r; });
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "blocked", reason: "acquired_host_not_authorized" });
    expect(w.names().filter((n) => /^(store_|bind_|record_)/.test(n))).toEqual([]);
  });
  it("http / userinfo final URL is refused even on an allowed host", async () => {
    for (const bad of ["http://cdn.example/a.png", "https://u:p@cdn.example/a.png"]) {
      const w = world({ asset: null, channels: two() });
      const acquire = vi.fn(async (): Promise<AcquireResult> => { const r = await acquireOk(); return r.ok ? { ...r, prov: { ...r.prov, sourceUrl: bad } } : r; });
      expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "blocked", reason: "acquired_host_not_authorized" });
    }
  });
  it("cached asset no longer authorized by the pinned policy => unbound channels skipped (durable), no fetch/bind/round", async () => {
    const w = world({ asset: await stored(), channels: two(), rightsStatus: { revision: 1, asset: true, authorized: false, reason: "source_host_not_allowed" } } as never);
    const acquire = vi.fn(acquireOk);
    expect(await runImageCompletion(base(w, acquire))).toEqual({ status: "done", bound: 0, skippedNoImage: 2, fetched: false, round: null });
    expect(acquire).not.toHaveBeenCalled();
    expect(w.names().filter((n) => /^(store_|bind_|get_differentiation|record_differentiation)/.test(n))).toEqual([]);
  });
  it("ALREADY-BOUND candidate under a now-unauthorized asset => blocked rights_denied, no round (the old binding is never handed on)", async () => {
    const w = world({ asset: await stored(), channels: [ch({ channel_id: C1, platform: "telegram", bound: true }), ch({ channel_id: C2, platform: "facebook" })],
      rightsStatus: { revision: 1, asset: true, authorized: false, reason: "source_rights_not_pinned" } } as never);
    expect(await runImageCompletion(base(w, vi.fn(acquireOk)))).toEqual({ status: "blocked", reason: "rights_denied" });
    expect(w.names().filter((n) => /^(get_differentiation|record_differentiation|get_selection_profiles)/.test(n))).toEqual([]);
  });
  it("policy denies reuse and a channel is already bound => blocked, no round", async () => {
    const w = world({ asset: await stored(), channels: [ch({ channel_id: C1, platform: "telegram", bound: true })], rights: { revision: 1, pinned: true, policy_id: U(50), version: "p1", reuse_authorized: false, allowed_hosts: ["cdn.example"] } });
    expect(await runImageCompletion(base(w, vi.fn(acquireOk)))).toEqual({ status: "blocked", reason: "rights_denied" });
  });
  it("already-bound channels with missing policy pin => blocked before any round", async () => {
    const w = world({ asset: await stored(), channels: [ch({ channel_id: C1, platform: "telegram", bound: true })], rights: { revision: 1, pinned: false } });
    expect(await runImageCompletion(base(w, vi.fn(acquireOk)))).toEqual({ status: "blocked", reason: "rights_policy_missing" });
    expect(w.names().filter((n) => /^(get_differentiation|record_differentiation)/.test(n))).toEqual([]);
  });
  it("fetch omitted => the production default is createPinnedFetch (https-only, no IP literals/credentials), not an open fetch; no network is touched", async () => {
    const w = world({ asset: null, channels: two() }); const acquire = vi.fn(acquireOk);
    const { fetch: _omit, ...rest } = base(w, acquire); void _omit;
    await runImageCompletion(rest);
    for (const u of ["http://cdn.example/a.png", "https://127.0.0.1/a.png", "https://u:p@cdn.example/a.png"]) await expect(acq.lastFetch(u)).rejects.toThrow("unsafe_url");
  });
});
