import { describe, expect, it } from "vitest";

import {
  IMAGE_GATE_REASONS,
  IMAGE_GATE_REASON_LABELS,
  approvalBlockedByGate,
  imageGateMessage,
  parseImageGateRows,
} from "./image-gate-status";

describe("parseImageGateRows", () => {
  it("maps ok / not_applicable / blocked rows and keeps only known reasons", () => {
    const map = parseImageGateRows([
      { request_id: "a", gate: "ok", reason: null },
      { request_id: "b", gate: "not_applicable", reason: null },
      { request_id: "c", gate: "blocked", reason: "image_duplicate" },
      { request_id: "d", gate: "blocked", reason: "something_invented" },
    ]);
    expect(map.get("a")).toEqual({ status: "ok" });
    expect(map.get("b")).toEqual({ status: "not_applicable" });
    expect(map.get("c")).toEqual({ status: "blocked", reason: "image_duplicate" });
    // An unrecognised cause is never invented: it degrades to the generic "unverified".
    expect(map.get("d")).toEqual({ status: "blocked", reason: "unverified" });
  });

  it("drops malformed rows and non-arrays (callers then see unknown, never ok)", () => {
    expect(parseImageGateRows(null).size).toBe(0);
    expect(parseImageGateRows({}).size).toBe(0);
    const map = parseImageGateRows([null, 3, { gate: "ok" }, { request_id: "x", gate: "maybe" }, { request_id: 1, gate: "ok" }]);
    expect(map.size).toBe(0);
  });
});

describe("approval eligibility is separate from rejection", () => {
  it("blocked always blocks approval; unknown blocks only external destinations; ok / n-a never block", () => {
    expect(approvalBlockedByGate({ status: "blocked", reason: "no_image" }, true)).toBe(true);
    expect(approvalBlockedByGate({ status: "blocked", reason: "no_image" }, false)).toBe(true);
    expect(approvalBlockedByGate({ status: "unknown" }, true)).toBe(true);
    expect(approvalBlockedByGate({ status: "unknown" }, false)).toBe(false);
    expect(approvalBlockedByGate({ status: "ok" }, true)).toBe(false);
    expect(approvalBlockedByGate({ status: "not_applicable" }, true)).toBe(false);
  });

  it("every reason has a Vietnamese label and messages exist exactly when approval is blocked", () => {
    for (const r of IMAGE_GATE_REASONS) {
      expect(IMAGE_GATE_REASON_LABELS[r].length).toBeGreaterThan(5);
      expect(imageGateMessage({ status: "blocked", reason: r }, true)).toBe(IMAGE_GATE_REASON_LABELS[r]);
    }
    expect(imageGateMessage({ status: "ok" }, true)).toBeNull();
    expect(imageGateMessage({ status: "unknown" }, false)).toBeNull();
    expect(imageGateMessage({ status: "unknown" }, true)).toMatch(/Chưa xác minh/);
  });
});
