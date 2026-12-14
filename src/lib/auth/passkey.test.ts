import { describe, expect, it } from "vitest";

import { PASSKEY_MESSAGES, isPasskeySupported, passkeyErrorMessage } from "./passkey";

describe("passkeyErrorMessage", () => {
  it("reports cancellation for aborted ceremony and NotAllowedError", () => {
    expect(passkeyErrorMessage({ code: "ERROR_CEREMONY_ABORTED" })).toBe(PASSKEY_MESSAGES.cancelled);
    expect(passkeyErrorMessage({ name: "NotAllowedError" })).toBe(PASSKEY_MESSAGES.cancelled);
    expect(passkeyErrorMessage({ cause: { name: "NotAllowedError" } })).toBe(PASSKEY_MESSAGES.cancelled);
  });

  it("returns a generic message otherwise and never leaks the original text", () => {
    const msg = passkeyErrorMessage({ message: "passkey_disabled: rp_id mismatch", code: "x" });
    expect(msg).toBe(PASSKEY_MESSAGES.failed);
    expect(msg).not.toContain("rp_id");
    expect(passkeyErrorMessage(null)).toBe(PASSKEY_MESSAGES.failed);
  });

  it("is unsupported without a browser", () => {
    expect(isPasskeySupported()).toBe(false);
  });
});
