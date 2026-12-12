import { describe, expect, it } from "vitest";

import { buildFacts, claimSha256, sha256, sourceContentSha256, type Claim } from "./claims";
import { REGISTRY_ID, registryRow } from "./fixtures";
import { IngestError, ingestSource, type IngestInput } from "./ingest";

const STORY_ID = "11111111-1111-4111-8111-111111111111";
type Args = Record<string, unknown>;
// Test double of the DB side only: recomputes fact ids/source hash from what it received, like ingest_story_source does.
const fakeRpc = (calls: Args[], tamper = false) => async (name: string, args: Args) => {
  if (name === "get_entity_registry") return registryRow;
  expect(name).toBe("ingest_story_source");
  calls.push(args);
  const facts = args.p_facts as { claim: Claim }[];
  const ids = buildFacts(STORY_ID, facts.map((f) => f.claim)).map((f) => f.factId);
  return { story_id: STORY_ID, revision: 1, source_sha256: sourceContentSha256({ title: args.p_title as string, summary: args.p_summary as string }), new_facts: ids.length, registry_id: args.p_registry_id, fact_ids: tamper ? ["f_0000000000000000"] : ids };
};
const input = (calls: Args[], o: Partial<IngestInput> = {}): IngestInput => ({
  rpc: fakeRpc(calls), workspaceId: "w", hubId: "h", storyId: null, eventKey: "alpha-beta-2026", identityVersion: "event-v4", identityResolved: true,
  sourceUrl: "https://example.test/a", title: "FC Alpha thắng Beta United 2-1.", summary: "", rssImageUrl: null, registryId: REGISTRY_ID, ...o,
});

describe("trusted source ingestion (TS boundary)", () => {
  it("canonical hash fixtures shared with tests/db/99o_cp06_trusted_ingestion.sql (TS == SQL parity)", () => {
    const claim: Claim = { subject: "t_a", predicate: "match_result", object: "t_b", value: "2-1", unit: "goals", polarity: "affirmed", modality: "stated", directed: true };
    expect(claimSha256(claim)).toBe("381bf5b449e8221be9d40ad385ee92e986fc01158267056db0ef729b15e0a5fe");
    expect(sourceContentSha256({ title: 'Đội "A" 😀 thắng\n', summary: "Tóm tắt\t" })).toBe("823a4cd9fe12d6a10def09bb0469c146af86a0b862599e1806f51d7c0c9d2a2a");
  });

  it("sends no caller-side hashes or fact ids; evidence is validated and recomputed ids match", async () => {
    const calls: Args[] = [];
    const r = await ingestSource(input(calls));
    expect(r).toMatchObject({ storyId: STORY_ID, revision: 1, newFacts: 1 });
    const facts = calls[0].p_facts as Record<string, unknown>[];
    expect(Object.keys(facts[0]).sort()).toEqual(["claim", "evidence"]);
    expect(facts[0].evidence).toEqual([{ field: "title", start: 0, end: 31, span_sha256: expect.stringMatching(/^[0-9a-f]{64}$/) }]);
    expect(calls[0]).not.toHaveProperty("p_content_sha256");
  });

  it("is deterministic: identical input => identical RPC payload (exact retry)", async () => {
    const a: Args[] = [], b: Args[] = [];
    await ingestSource(input(a));
    await ingestSource(input(b));
    expect(b).toEqual(a);
  });

  it("astral characters: evidence offsets are Unicode code points, not UTF-16 units", async () => {
    const calls: Args[] = [];
    const summary = "😀😀 Văn Huy nghỉ 3 tuần vì chấn thương.";
    const r = await ingestSource(input(calls, { title: "Tin nhanh", summary }));
    expect(r.newFacts).toBe(1);
    const ev = (calls[0].p_facts as { evidence: { field: string; start: number; end: number }[] }[])[0].evidence[0];
    expect(ev).toMatchObject({ field: "summary", start: 0, end: Array.from(summary).length });
    expect(ev.end).toBeLessThan(summary.length);
  });

  it("NFD source text: evidence offsets and span hash are over the RAW (unnormalised) text", async () => {
    const calls: Args[] = [];
    const summary = "Văn Huy nghỉ 3 tuần vì chấn thương.".normalize("NFD");
    const r = await ingestSource(input(calls, { title: "Tin nhanh", summary }));
    const ev = (calls[0].p_facts as { evidence: { start: number; end: number; span_sha256: string }[] }[])[0].evidence[0];
    expect(r.newFacts).toBe(1);
    expect(ev).toMatchObject({ start: 0, end: Array.from(summary).length, span_sha256: sha256(summary) });
    expect(sha256(summary)).not.toBe(sha256(summary.normalize("NFC")));
  });

  it("unsupported / hedged sentences come back as explicit skips, never facts", async () => {
    const calls: Args[] = [];
    const r = await ingestSource(input(calls, { title: "FC Alpha không thắng Beta United 2-1." }));
    expect(calls[0].p_facts).toEqual([]);
    expect(r.skips.map((s) => s.reason)).toEqual(["polarity_or_modality"]);
  });

  it("fails closed before any RPC: lone surrogate and non-https / malformed RSS URL", async () => {
    const calls: Args[] = [];
    await expect(ingestSource(input(calls, { title: "FC Alpha thắng Beta United 2-1.\ud83d" }))).rejects.toMatchObject({ code: "invalid_source_text" });
    for (const u of ["http://cdn.example.test/a.jpg", "https://user@cdn.example.test/a.jpg", "https://cdn.example.test/a b.jpg", "javascript:alert(1)"]) {
      await expect(ingestSource(input(calls, { rssImageUrl: u }))).rejects.toBeInstanceOf(IngestError);
    }
    expect(calls).toHaveLength(0);
  });

  it("passes the RSS URL (or null) through unchanged for the write-once pin", async () => {
    const calls: Args[] = [];
    await ingestSource(input(calls, { rssImageUrl: "https://cdn.example.test/a.jpg" }));
    await ingestSource(input(calls));
    expect(calls.map((c) => c.p_rss_image_url)).toEqual(["https://cdn.example.test/a.jpg", null]);
  });

  it("TS/SQL fact-id drift or a malformed RPC result is refused", async () => {
    await expect(ingestSource(input([], { rpc: fakeRpc([], true) }))).rejects.toMatchObject({ code: "hash_parity_mismatch" });
    await expect(ingestSource(input([], { rpc: async (n) => (n === "get_entity_registry" ? registryRow : {}) }))).rejects.toMatchObject({ code: "malformed_result" });
  });

  it("registry is loaded from the DB by id (callers cannot inject entities); outlet attribution/rumour modality comes from the pinned registry", async () => {
    const title = "Theo Báo Mẫu, Nam Quang đàm phán với Gamma City.";
    const withRegistry = (reg: unknown) => { const calls: Args[] = []; const base = fakeRpc(calls); return { calls, rpc: async (n: string, a: Args) => (n === "get_entity_registry" ? reg : base(n, a)) }; };
    const ok = withRegistry(registryRow);
    const r = await ingestSource(input(ok.calls, { rpc: ok.rpc, title }));
    const facts = ok.calls[0].p_facts as { claim: Claim }[];
    expect(r.newFacts).toBe(1);
    expect(facts[0].claim).toMatchObject({ modality: "reported", attributedTo: "Báo Mẫu" });
    expect(ok.calls[0].p_registry_id).toBe(REGISTRY_ID);
    // same text, registry WITHOUT that outlet: unsupported source => skip, never an invented fact
    const noOutlet = withRegistry({ ...registryRow, outlets: [] });
    expect((await ingestSource(input(noOutlet.calls, { rpc: noOutlet.rpc, title }))).newFacts).toBe(0);
  });

  it("unresolved / malformed / mismatched registry fails closed before any ingest call", async () => {
    for (const reg of [null, { ...registryRow, entities: [] }, { ...registryRow, extra: 1 }, { ...registryRow, id: "00000000-0000-4000-8000-0000000000bb" }]) {
      const calls: Args[] = []; const base = fakeRpc(calls);
      await expect(ingestSource(input(calls, { rpc: async (n, a) => (n === "get_entity_registry" ? reg : base(n, a)) }))).rejects.toBeInstanceOf(Error);
      expect(calls).toHaveLength(0);
    }
  });
});
