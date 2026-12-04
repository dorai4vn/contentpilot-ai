import { describe, expect, it } from "vitest";

import { parseReasonCodes, publicationBadges, scoreEvidence } from "./newsroom-model";

const NOW = Date.parse("2026-12-04T00:00:00Z");
const future = "2026-12-10T00:00:00Z", past = "2026-11-01T00:00:00Z";

describe("publicationBadges", () => {
  it("is empty when no request exists (never implies published)", () => {
    expect(publicationBadges([], [], NOW)).toEqual([]);
  });
  it("orders most advanced first and keeps every real state (so badges match the status filter)", () => {
    const b = publicationBadges(
      [{ post_id: "p", status: "approved", expires_at: future }, { post_id: "p", status: "pending", expires_at: future }],
      [{ post_id: "p", status: "succeeded" }], NOW);
    expect(b.map((x) => x.key)).toEqual(["sent", "pending", "approved"]);
  });
  it("marks a pending request past expiry as expired, not pending", () => {
    expect(publicationBadges([{ post_id: "p", status: "pending", expires_at: past }], [], NOW).map((x) => x.key)).toEqual(["expired"]);
  });
  it("maps delivery states and ignores unknown values", () => {
    expect(publicationBadges([], [{ post_id: "p", status: "failed" }, { post_id: "p", status: "queued" }, { post_id: "p", status: "weird" }], NOW).map((x) => x.key)).toEqual(["failed", "sending"]);
  });
});

describe("scoreEvidence", () => {
  it("returns null without a stored assessment", () => {
    expect(scoreEvidence(null)).toBeNull();
    expect(scoreEvidence({})).toBeNull();
    expect(scoreEvidence([1])).toBeNull();
  });
  it("reads only stored values; missing components are omitted, not zero", () => {
    const e = scoreEvidence({ reason: "Trận lớn", decision: "threshold_met", rubricVersion: "sports-v2", threshold: 7, components: { eventImportance: 8, reach: 9, freshness: 6.5 }, publishedAt: "2026-12-03T10:00:00Z" });
    expect(e).toMatchObject({ reason: "Trận lớn", decision: "threshold_met", threshold: 7, freshness: 6.5 });
    expect(e?.components).toEqual([{ label: "Tầm quan trọng", value: 8 }]);
  });
  it("ignores wrong-typed fields", () => {
    expect(scoreEvidence({ reason: 5, threshold: "7", components: "x" })).toMatchObject({ reason: null, threshold: null, components: [] });
  });
});

it("parseReasonCodes keeps only objects with a string code", () => {
  expect(parseReasonCodes([{ code: "same_event_key" }, { code: 1 }, null, "x"])).toEqual([{ code: "same_event_key" }]);
  expect(parseReasonCodes({})).toEqual([]);
});
