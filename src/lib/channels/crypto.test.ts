import { randomBytes } from "node:crypto";
import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { CredentialDecryptError, CredentialKeyError, credentialKeyConfigured, decryptCredential, encryptCredential } from "./crypto";

const key = randomBytes(32).toString("base64");
const other = randomBytes(32).toString("base64");
const scope = { workspaceId: "w1", hubId: "h1", channelId: "c1", version: 1 };
const TOKEN = "123456:ABC-secret-token";

describe("credential encryption", () => {
  it("round-trips and never leaves the plaintext in the stored value", () => {
    const { ciphertext, keyId } = encryptCredential(TOKEN, scope, { CHANNEL_CREDENTIAL_KEY: key });
    expect(ciphertext).not.toContain("ABC-secret");
    expect(ciphertext.startsWith(`v1.${keyId}.`)).toBe(true);
    expect(decryptCredential(ciphertext, scope, { CHANNEL_CREDENTIAL_KEY: key })).toBe(TOKEN);
  });
  it("uses a fresh salt/iv each time", () => {
    const env = { CHANNEL_CREDENTIAL_KEY: key };
    expect(encryptCredential(TOKEN, scope, env).ciphertext).not.toBe(encryptCredential(TOKEN, scope, env).ciphertext);
  });
  it("fails closed without a valid key (encrypt and decrypt)", () => {
    expect(() => encryptCredential(TOKEN, scope, {})).toThrow(CredentialKeyError);
    expect(() => encryptCredential(TOKEN, scope, { CHANNEL_CREDENTIAL_KEY: "short" })).toThrow(CredentialKeyError);
    const { ciphertext } = encryptCredential(TOKEN, scope, { CHANNEL_CREDENTIAL_KEY: key });
    expect(() => decryptCredential(ciphertext, scope, {})).toThrow(CredentialKeyError);
    expect(credentialKeyConfigured({})).toBe(false);
    expect(credentialKeyConfigured({ CHANNEL_CREDENTIAL_KEY: key })).toBe(true);
  });
  it("is bound to workspace, hub, channel and version", () => {
    const env = { CHANNEL_CREDENTIAL_KEY: key };
    const { ciphertext } = encryptCredential(TOKEN, scope, env);
    for (const bad of [{ ...scope, hubId: "h2" }, { ...scope, workspaceId: "w2" }, { ...scope, channelId: "c2" }, { ...scope, version: 2 }]) {
      expect(() => decryptCredential(ciphertext, bad, env)).toThrow(CredentialDecryptError);
    }
  });
  it("rejects a wrong key, tampering and malformed input, with errors that carry no secret", () => {
    const { ciphertext } = encryptCredential(TOKEN, scope, { CHANNEL_CREDENTIAL_KEY: key });
    expect(() => decryptCredential(ciphertext, scope, { CHANNEL_CREDENTIAL_KEY: other })).toThrow(CredentialDecryptError);
    const parts = ciphertext.split(".");
    parts[5] = Buffer.from("tampered").toString("base64url");
    let message = "";
    try { decryptCredential(parts.join("."), scope, { CHANNEL_CREDENTIAL_KEY: key }); } catch (e) { message = String(e); }
    expect(message).toContain("could not be decrypted");
    expect(message).not.toContain(TOKEN);
    expect(() => decryptCredential("garbage", scope, { CHANNEL_CREDENTIAL_KEY: key })).toThrow(CredentialDecryptError);
  });
  it("keeps a Facebook Connect session ciphertext apart from channel credentials and from other users", () => {
    const env = { CHANNEL_CREDENTIAL_KEY: key };
    const fb = { purpose: "fbconnect" as const, workspaceId: "w1", hubId: "h1", userId: "u1" };
    const { ciphertext } = encryptCredential(TOKEN, fb, env);
    expect(decryptCredential(ciphertext, fb, env)).toBe(TOKEN);
    expect(() => decryptCredential(ciphertext, { ...fb, userId: "u2" }, env)).toThrow(CredentialDecryptError);
    expect(() => decryptCredential(ciphertext, { workspaceId: "w1", hubId: "h1", channelId: "u1", version: 1 }, env)).toThrow(CredentialDecryptError);
    expect(() => decryptCredential(encryptCredential(TOKEN, scope, env).ciphertext, fb, env)).toThrow(CredentialDecryptError);
  });
  it("decrypts with the previous key during master-key rotation", () => {
    const { ciphertext } = encryptCredential(TOKEN, scope, { CHANNEL_CREDENTIAL_KEY: key });
    expect(decryptCredential(ciphertext, scope, { CHANNEL_CREDENTIAL_KEY: other, CHANNEL_CREDENTIAL_KEY_PREVIOUS: key })).toBe(TOKEN);
  });
});
