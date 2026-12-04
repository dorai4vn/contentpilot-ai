import { expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createClient: vi.fn() }));

import { chunkByEncodedLength, sortDedup } from "./football-news";

it("chunks URLs so no request exceeds the encoded-length budget, keeping every URL once and in order", () => {
  const urls = Array.from({ length: 25 }, (_, i) => `https://tuoitre.vn/${i}-${"x".repeat(1000)}`);
  const chunks = chunkByEncodedLength(urls, 6000);
  expect(chunks.flat()).toEqual(urls);
  for (const c of chunks) expect(c.reduce((n, u) => n + encodeURIComponent(u).length + 3, 0)).toBeLessThanOrEqual(6000);
  expect(chunks.length).toBeGreaterThan(1);
  expect(chunkByEncodedLength([])).toEqual([]);
});

it("orders dedup history newest first with deterministic tie-breaks regardless of arrival order", () => {
  const e = (url: string, decision: "duplicate" | "follow_up", at: string) => ({ decision, source_url: url, created_at: at, reasons: [], role: "skipped_duplicate" as const });
  const items = [e("https://b", "duplicate", "2026-12-01T00:00:00Z"), e("https://a", "follow_up", "2026-12-01T00:00:00Z"), e("https://z", "duplicate", "2026-12-02T00:00:00Z"), e("https://a", "duplicate", "2026-12-01T00:00:00Z")];
  const expected = sortDedup(items).map((x) => `${x.source_url}|${x.decision}`);
  expect(expected).toEqual(["https://z|duplicate", "https://a|duplicate", "https://a|follow_up", "https://b|duplicate"]);
  expect(sortDedup([...items].reverse()).map((x) => `${x.source_url}|${x.decision}`)).toEqual(expected);
});
