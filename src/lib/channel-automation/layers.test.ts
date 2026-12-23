import { describe, expect, it } from "vitest";

import { describeLayers, describeQuota, minutesToTime, stopKey, timeToMinutes } from "./layers";

describe("stopKey (remount key: no stale scope/version/intent in StopControl)", () => {
  const s = (scopeId: string, version: number, active: boolean) => ({ scopeId, active, version, reasonCode: null, setAt: "" });
  it("differs across two HUBs with opposite stop states and the SAME version", () => {
    expect(stopKey(s("hub-a", 3, true))).not.toBe(stopKey(s("hub-b", 3, false)));
  });
  it("differs after a refresh (new version or flipped flag) and for an unreadable row", () => {
    expect(stopKey(s("hub-a", 3, true))).not.toBe(stopKey(s("hub-a", 4, true)));
    expect(stopKey(s("hub-a", 3, true))).not.toBe(stopKey(s("hub-a", 3, false)));
    expect(stopKey(null)).toBe("none");
  });
});

const cfg = (o = {}) => ({ participates: true, configured_mode: "auto" as const, auto_persistent_opt_in: false, window_start_min: null, window_end_min: null, days_mask: 0, min_gap_minutes: 60, daily_quota: 5, version: 1, ...o });
const row = (o = {}) => ({ config: cfg(), stop: { hub: false, group: false, channel: false }, status: "active" as const, enabled: true, credentialStatus: "active" as const, ...o });

describe("describeLayers (UX-06/14)", () => {
  it("distinguishes persistent Auto from timed Auto", () => {
    expect(describeLayers(row({ config: cfg({ auto_persistent_opt_in: true }) })).config.label).toContain("Auto liên tục");
    expect(describeLayers(row()).config.label).toContain("Auto có thời hạn");
  });
  it("configured Auto + stop => effective Blocked with the real reason, never 'running'", () => {
    const l = describeLayers(row({ stop: { hub: true, group: false, channel: false } }));
    expect(l.effective.label).toBe("Hiệu lực: Bị chặn");
    expect(l.blocks.reasons).toEqual(["Emergency Stop HUB"]);
    expect(JSON.stringify(l)).not.toMatch(/đang chạy/i);
  });
  it("unreadable stop => 'Không xác định', not 'no stop'", () => {
    const l = describeLayers(row({ stop: { hub: null, group: false, channel: false } }));
    expect(l.blocks.unknown).toBe(true);
    expect(l.effective.label).toContain("Không xác định");
  });
  it("no config row / not participating => Off (closed default)", () => {
    expect(describeLayers(row({ config: null })).effective.label).toBe("Hiệu lực: Tắt");
    expect(describeLayers(row({ config: cfg({ participates: false, configured_mode: "off" }) })).effective.label).toBe("Hiệu lực: Tắt");
  });
  it("a configured, unblocked mode is not claimed as running (project mode/quota are Checkpoint B)", () => {
    expect(describeLayers(row()).effective.label).toContain("Không xác định");
  });
  it("archived / disabled channel and missing credential are parent blocks", () => {
    const l = describeLayers(row({ status: "archived", enabled: false, credentialStatus: "none" }));
    expect(l.blocks.reasons).toHaveLength(3);
  });
  it("time helpers round-trip", () => { expect(minutesToTime(605)).toBe("10:05"); expect(timeToMinutes("10:05")).toBe(605); expect(timeToMinutes("")).toBeNull(); });
});

describe("describeLayers with the authoritative effective snapshot (7.1-A)", () => {
  const eff = (o = {}) => ({ status: "no_known_blocker" as const, blocker: null, effectiveMode: "semi" as const, projectMode: "semi" as const, autoSource: null, quota: { status: "known" as const, remaining: 3, partial: false }, ...o });
  it("parent block wins and names the real blocker; configured stays separate", () => {
    const l = describeLayers(row({ effective: eff({ status: "blocked", blocker: "stopped_hub", effectiveMode: "auto" }) }));
    expect(l.effective.tone).toBe("red");
    expect(l.blocks.reasons).toContain("Emergency Stop HUB");
    expect(l.config.label).toContain("Cấu hình");
  });
  it("no known blocker is informational: never 'running' or 'allowed'", () => {
    const l = describeLayers(row({ effective: eff() }));
    expect(l.effective.label).toContain("không phải cho phép gửi");
    expect(JSON.stringify(l)).not.toMatch(/đang chạy|được phép gửi/i);
  });
  it("project Off => effective Tắt even when the channel is configured Auto", () => {
    expect(describeLayers(row({ effective: eff({ effectiveMode: "off", projectMode: "off" }) })).effective.label).toBe("Hiệu lực: Tắt");
  });
  it("no snapshot (unreadable) keeps the explicit unknown", () => {
    expect(describeLayers(row({ effective: null })).effective.label).toContain("Không xác định");
  });
  it("quota text: unknown / missing cap / partial / exhausted are explicit, never a synthesized number", () => {
    expect(describeQuota(null)).toContain("Không xác định");
    expect(describeQuota(eff({ quota: { status: "cap_missing", remaining: null, partial: false } }))).toContain("thiếu hạn mức");
    expect(describeQuota(eff({ quota: { status: "partial", remaining: 2, partial: true } }))).toContain("một phần");
    expect(describeQuota(eff({ quota: { status: "exhausted", remaining: 0, partial: false } }))).toContain("đã hết");
  });
});
