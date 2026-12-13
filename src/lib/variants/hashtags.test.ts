import { describe, expect, it } from "vitest";
import { HASHTAG_RE, itemSchema, mapBatchOutput, renderPublishable } from "./batch";

const seg = { field: "body" as const, text: "FC Alpha thắng.", break_after: false, intent: "assert" as const, claim_ids: [] as string[] };
const item = (hashtags: string[]) => ({ output_id: "o1", segments: [seg], hashtags, emoji_used: false });
const map = (hashtags: string[]) => mapBatchOutput({ text: JSON.stringify({ outputs: [item(hashtags)] }), finishReason: "stop" }, { o1: "c1" });

describe("CP06 hashtag contract", () => {
  it("renders tags exactly once on a final line; none => unchanged text", () => {
    expect(renderPublishable(item([]))).toBe("FC Alpha thắng.");
    expect(renderPublishable(item(["#Alpha", "#BóngĐá"]))).toBe("FC Alpha thắng.\n#Alpha #BóngĐá");
    const r = map(["#Alpha"]);
    expect(r.kind === "mapped" && r.items[0].kind === "ok" && r.items[0].rendered).toBe("FC Alpha thắng.\n#Alpha");
  });
  it("accepts Vietnamese Unicode tags, rejects malformed ones (never silently dropped)", () => {
    for (const t of ["#BóngĐá", "#đội_tuyển", "#V.League"]) expect(HASHTAG_RE.test(t)).toBe(true);
    for (const t of ["", "#", "Alpha", "# a", "#a b", "#a#b", "#a b", "#a​b", "#" + "x".repeat(60)]) expect(HASHTAG_RE.test(t), t).toBe(false);
    const r = map(["#ok", "bad tag"]);
    expect(r.kind === "mapped" && r.items[0].kind).toBe("item_invalid");
  });
  it("duplicates are refused case- and NFC-insensitively", () => {
    expect(itemSchema.safeParse(item(["#Đội", "#đội"])).success).toBe(false);
    expect(itemSchema.safeParse(item(["#é", "#é"])).success).toBe(false);
    expect(itemSchema.safeParse(item(["#a", "#b"])).success).toBe(true);
  });
  it("count cap 30 and final length cap include the tag line", () => {
    expect(itemSchema.safeParse(item(Array.from({ length: 31 }, (_, i) => `#t${i}`))).success).toBe(false);
    const segs = Array.from({ length: 7 }, () => ({ ...seg, text: "a".repeat(570) })); // 3996 chars without tags
    const run = (tags: string[]) => mapBatchOutput({ text: JSON.stringify({ outputs: [{ ...item(tags), segments: segs }] }) }, { o1: "c1" });
    expect(run([])).toMatchObject({ items: [{ kind: "ok" }] });
    expect(run(["#" + "x".repeat(59)])).toMatchObject({ items: [{ kind: "item_invalid" }] });
  });
});
