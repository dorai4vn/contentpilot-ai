import { describe, expect, it } from "vitest";

import { buildActivity, formatDubaiClock, formatDubaiDate, formatDubaiStamp } from "./dubai-time";

describe("dubai-time", () => {
  it("formats UTC+4 across the date boundary", () => {
    const t = Date.parse("2026-12-31T21:05:00Z");
    expect(formatDubaiStamp(t)).toBe("01/01 01:05");
    expect(formatDubaiClock(t)).toBe("01:05");
    expect(formatDubaiDate(t)).toBe("01/01/2027");
  });
  it("is safe for invalid input", () => {
    expect(formatDubaiStamp(null)).toBeNull();
    expect(formatDubaiStamp(NaN)).toBeNull();
    expect(formatDubaiClock(Infinity)).toBeNull();
  });
  it("orders mixed news/events newest-first by epoch (not string), stable on ties, invalid last, bounded", () => {
    const news = [
      { source_url: "u1", title: "A", created_at: "2026-12-01T10:00:00Z" },
      { source_url: "u2", title: "B", created_at: "2026-12-01T12:00:00+02:00" }, // == 10:00Z tie with A
      { source_url: "u3", title: "bad", created_at: "x" },
    ];
    const events = [{ from_mode: "semi", to_mode: "auto", created_at: "2026-12-01T10:30:00Z" }];
    const out = buildActivity(news, events)!;
    expect(out.map((e) => e.label)).toEqual(["Chế độ SEMI → AUTO", "A", "B", "bad"]);
    expect(buildActivity(news, events, 2)).toHaveLength(2);
  });
  it("distinguishes unknown (both null) from empty and partial", () => {
    expect(buildActivity(null, null)).toBeNull();
    expect(buildActivity([], [])).toEqual([]);
    expect(buildActivity(null, [{ from_mode: "off", to_mode: "semi", created_at: "2026-12-01T00:00:00Z" }])).toHaveLength(1);
  });
});
