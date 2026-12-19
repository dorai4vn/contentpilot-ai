import { describe, expect, it } from "vitest";

import { describeLayers, minutesToTime, timeToMinutes } from "./layers";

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
