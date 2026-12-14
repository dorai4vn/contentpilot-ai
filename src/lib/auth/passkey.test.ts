import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  PASSKEY_MESSAGES,
  isPasskeyRolloutEnabled,
  isPasskeySupported,
  passkeyErrorMessage,
  runPasskeyEnroll,
  runPasskeySignIn,
} from "./passkey";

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

describe("rollout flag", () => {
  afterEach(() => vi.unstubAllEnvs());

  it("is off by default and only on for exactly 'true'", () => {
    expect(isPasskeyRolloutEnabled()).toBe(false);
    vi.stubEnv("NEXT_PUBLIC_PASSKEY_ROLLOUT", "1");
    expect(isPasskeyRolloutEnabled()).toBe(false);
    vi.stubEnv("NEXT_PUBLIC_PASSKEY_ROLLOUT", "true");
    expect(isPasskeyRolloutEnabled()).toBe(true);
  });
});

describe("passkey flows (mocked SDK)", () => {
  beforeEach(() => vi.stubGlobal("window", { PublicKeyCredential: class {} }));
  afterEach(() => vi.unstubAllGlobals());

  const auth = (over: Partial<Parameters<typeof runPasskeySignIn>[0]>) => ({
    signInWithPasskey: vi.fn().mockResolvedValue({ data: { session: {} }, error: null }),
    registerPasskey: vi.fn().mockResolvedValue({ error: null }),
    ...over,
  });

  it("sign-in succeeds only with a session", async () => {
    expect(await runPasskeySignIn(auth({}))).toEqual({ ok: true });
  });

  it("sign-in without a session fails", async () => {
    const a = auth({ signInWithPasskey: vi.fn().mockResolvedValue({ data: { session: null }, error: null }) });
    expect(await runPasskeySignIn(a)).toEqual({ ok: false, message: PASSKEY_MESSAGES.failed });
  });

  it("sign-in failure and cancel map to safe messages", async () => {
    const fail = auth({ signInWithPasskey: vi.fn().mockResolvedValue({ data: null, error: { message: "passkey_disabled" } }) });
    expect(await runPasskeySignIn(fail)).toEqual({ ok: false, message: PASSKEY_MESSAGES.failed });
    const cancel = auth({ signInWithPasskey: vi.fn().mockRejectedValue({ name: "NotAllowedError" }) });
    expect(await runPasskeySignIn(cancel)).toEqual({ ok: false, message: PASSKEY_MESSAGES.cancelled });
  });

  it("enrollment succeeds for an authenticated user and fails without one", async () => {
    expect(await runPasskeyEnroll(auth({}))).toEqual({ ok: true });
    const noSession = auth({ registerPasskey: vi.fn().mockResolvedValue({ error: { message: "not authenticated" } }) });
    expect(await runPasskeyEnroll(noSession)).toEqual({ ok: false, message: PASSKEY_MESSAGES.failed });
  });

  it("unsupported browser never calls the SDK (password fallback message)", async () => {
    vi.unstubAllGlobals();
    const a = auth({});
    expect(await runPasskeySignIn(a)).toEqual({ ok: false, message: PASSKEY_MESSAGES.unsupported });
    expect(a.signInWithPasskey).not.toHaveBeenCalled();
  });
});
