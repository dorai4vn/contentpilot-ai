import "server-only";

import { createCipheriv, createDecipheriv, createHash, hkdfSync, randomBytes } from "node:crypto";

/**
 * Application-level (envelope-style) encryption of channel credentials (CP04).
 *
 * Why not Supabase Vault: Vault decrypts INSIDE the database for any SECURITY DEFINER caller, needs project-level extension
 * and key settings that this repository must not change, and cannot be reproduced in the disposable test database. Here the
 * database stores only ciphertext and never holds a key, so a database reader, a backup or a SQL injection cannot recover a
 * token, and the server key alone is useless without the rows. Trade-off: the app server holds the master key (ENV).
 *
 * Scheme: master key (32 bytes, base64, `CHANNEL_CREDENTIAL_KEY`) -> HKDF-SHA256(salt = random 16 bytes) -> per-credential
 * AES-256-GCM key. AAD binds the ciphertext to workspace|hub|channel|version, so a copied/moved ciphertext never decrypts.
 * Fails CLOSED: a missing/short/invalid key throws; nothing is ever stored or decrypted without it.
 * Format: v1.<keyId>.<salt>.<iv>.<tag>.<ciphertext> (base64url). keyId = first 12 hex of sha256(key) (not secret).
 * Master-key rotation: set the new key as CHANNEL_CREDENTIAL_KEY and the old one as CHANNEL_CREDENTIAL_KEY_PREVIOUS; rotate
 * each credential (re-enter the token) and then drop the previous key.
 */
export class CredentialKeyError extends Error {
  constructor() {
    super("Credential encryption is not configured");
    this.name = "CredentialKeyError";
  }
}
export class CredentialDecryptError extends Error {
  constructor() {
    super("Credential could not be decrypted");
    this.name = "CredentialDecryptError";
  }
}

type Env = Record<string, string | undefined>;
export type CredentialScope =
  | { workspaceId: string; hubId: string; channelId: string; version: number }
  // FB1 pending Page-picker session: own AAD prefix, so it never decrypts as (or from) a channel credential.
  | { purpose: "fbconnect"; workspaceId: string; hubId: string; userId: string };

function parseKey(raw: string | undefined): Buffer | null {
  if (!raw) return null;
  const key = Buffer.from(raw.trim(), "base64");
  return key.length === 32 ? key : null;
}
const keyId = (key: Buffer) => createHash("sha256").update(key).digest("hex").slice(0, 12);

/** True when an encryption key is configured and valid (the UI uses it to disable credential forms; never prints the key). */
export function credentialKeyConfigured(env: Env = process.env): boolean {
  return parseKey(env.CHANNEL_CREDENTIAL_KEY) !== null;
}

const aad = (s: CredentialScope) =>
  Buffer.from("purpose" in s ? `fbconnect|${s.workspaceId}|${s.hubId}|${s.userId}` : `cp04|${s.workspaceId}|${s.hubId}|${s.channelId}|${s.version}`, "utf8");
const b64 = (b: Buffer) => b.toString("base64url");

export function encryptCredential(plaintext: string, scope: CredentialScope, env: Env = process.env): { keyId: string; ciphertext: string } {
  const key = parseKey(env.CHANNEL_CREDENTIAL_KEY);
  if (!key) throw new CredentialKeyError();
  const salt = randomBytes(16);
  const iv = randomBytes(12);
  const derived = Buffer.from(hkdfSync("sha256", key, salt, "cp04-channel-credential", 32));
  const cipher = createCipheriv("aes-256-gcm", derived, iv);
  cipher.setAAD(aad(scope));
  const body = Buffer.concat([cipher.update(plaintext, "utf8"), cipher.final()]);
  const id = keyId(key);
  return { keyId: id, ciphertext: ["v1", id, b64(salt), b64(iv), b64(cipher.getAuthTag()), b64(body)].join(".") };
}

export function decryptCredential(ciphertext: string, scope: CredentialScope, env: Env = process.env): string {
  const keys = [parseKey(env.CHANNEL_CREDENTIAL_KEY), parseKey(env.CHANNEL_CREDENTIAL_KEY_PREVIOUS)].filter((k): k is Buffer => k !== null);
  if (keys.length === 0) throw new CredentialKeyError();
  const parts = ciphertext.split(".");
  if (parts.length !== 6 || parts[0] !== "v1") throw new CredentialDecryptError();
  const key = keys.find((k) => keyId(k) === parts[1]);
  if (!key) throw new CredentialDecryptError();
  try {
    const derived = Buffer.from(hkdfSync("sha256", key, Buffer.from(parts[2], "base64url"), "cp04-channel-credential", 32));
    const decipher = createDecipheriv("aes-256-gcm", derived, Buffer.from(parts[3], "base64url"));
    decipher.setAAD(aad(scope));
    decipher.setAuthTag(Buffer.from(parts[4], "base64url"));
    return Buffer.concat([decipher.update(Buffer.from(parts[5], "base64url")), decipher.final()]).toString("utf8");
  } catch {
    throw new CredentialDecryptError();
  }
}
