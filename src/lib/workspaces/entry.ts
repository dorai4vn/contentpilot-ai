/**
 * CP01: where an authenticated user lands from `/dashboard`. Pure functions (unit tested); the caller supplies the
 * workspaces the user is *currently* a member of (read under RLS), so a revoked/forged default can never be entered.
 */
import { z } from "zod";

/** Cookie holding the last chosen workspace id. It is only a hint: membership is re-checked on every request. */
export const DEFAULT_WORKSPACE_COOKIE = "cp_default_workspace";

export type EntryDecision =
  | { kind: "enter"; workspaceId: string; reason: "single" | "remembered" }
  | { kind: "create" }
  | { kind: "picker"; reason: "multiple" | "no-valid-default" | "forced" | "disabled" };

/**
 * Reversible UI flag. Control Center entry is ON unless CONTROL_CENTER_ENTRY is exactly "off"
 * (set it to "off" to restore the previous /dashboard behaviour without a deploy of code changes).
 */
export function controlCenterEntryEnabled(value: string | undefined): boolean {
  return value?.trim().toLowerCase() !== "off";
}

/** Returns the cookie value only when it is a well-formed uuid; anything else is treated as "no default". */
export function parseRememberedWorkspace(value: unknown): string | null {
  const parsed = z.uuid().safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function resolveWorkspaceEntry(input: {
  workspaces: readonly { id: string }[];
  remembered: unknown;
  enabled: boolean;
  /** `/dashboard?all=1`: user explicitly asked for the workspace list. */
  forcePicker?: boolean;
}): EntryDecision {
  const { workspaces } = input;
  if (workspaces.length === 0) return { kind: "create" };
  if (!input.enabled) return { kind: "picker", reason: "disabled" };
  if (input.forcePicker) return { kind: "picker", reason: "forced" };
  if (workspaces.length === 1) return { kind: "enter", workspaceId: workspaces[0].id, reason: "single" };
  const remembered = parseRememberedWorkspace(input.remembered);
  const match = remembered ? workspaces.find((ws) => ws.id === remembered) : undefined;
  if (match) return { kind: "enter", workspaceId: match.id, reason: "remembered" };
  return { kind: "picker", reason: remembered ? "no-valid-default" : "multiple" };
}

/** Target after entering: a safe, internal workspace overview path (never user-supplied). */
export function workspaceHomePath(workspaceId: string): string {
  return `/w/${workspaceId}`;
}
