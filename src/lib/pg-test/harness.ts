import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
/** psql-transport helpers for the CP06 real-PG tests (disposable DB only; CP06_PG_URL). Acts as the NOLOGIN engine role, no service-role. */
export const URL_ = process.env.CP06_PG_URL;
if (process.env.CP06_REQUIRE_PG === "1" && !URL_) throw new Error("CP06_REQUIRE_PG=1 but CP06_PG_URL is unset: real-PG tests must not be skipped");
export const psql = (sql: string) => execFileSync("psql", [URL_!, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1"], { input: sql, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] }).trim();
export const lit = (v: unknown): string => v === null ? "null" : typeof v === "boolean" ? String(v) : typeof v === "string" ? (v.startsWith("\\x") ? `'${v}'::bytea` : `'${v.replace(/'/g, "''")}'`) : typeof v === "number" ? String(v) : `'${JSON.stringify(v).replace(/'/g, "''")}'::jsonb`;
export const rpc = async (fn: string, args: Record<string, unknown>) => {
  const call = Object.entries(args).map(([k, v]) => `${k} => ${lit(v)}`).join(", ");
  let out: string;
  try { out = psql(`\\set VERBOSITY verbose\nset role contentpilot_cp06_engine; select public.${fn}(${call});`).split("\n").filter((l) => l !== "SET").pop() ?? ""; }
  catch (e) { // psql has no SQLSTATE on the thrown error: recover it from the verbose message so callers can branch on it like on a real Postgres error
    const m = /ERROR:\s+(\w{5}):/.exec(String((e as { stderr?: unknown }).stderr ?? e));
    throw Object.assign(e as Error, { code: m?.[1] });
  }
  try { return JSON.parse(out); } catch { return out; }
};
export const sha = (t: string) => createHash("sha256").update(t).digest("hex");
