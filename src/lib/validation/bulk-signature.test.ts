import { describe, expect, it } from "vitest";

import { bulkSignature } from "./channel-automation";

describe("bulkSignature (Auto confirmation binding)", () => {
  const patch = { configured_mode: "auto" };
  it("is order-independent for the same selection + patch", () => expect(bulkSignature(["b|1", "a|2"], patch)).toBe(bulkSignature(["a|2", "b|1"], patch)));
  it("changes when a target, its displayed version, or the patch changes (confirmation lapses)", () => {
    const base = bulkSignature(["a|2"], patch);
    expect(bulkSignature(["a|2", "b|1"], patch)).not.toBe(base);
    expect(bulkSignature(["a|3"], patch)).not.toBe(base);
    expect(bulkSignature(["a|2"], { ...patch, auto_persistent_opt_in: true })).not.toBe(base);
    expect(bulkSignature([], {})).not.toBe(""); // an empty stored confirmation never matches
  });
});
