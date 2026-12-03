import { describe, expect, it } from "vitest";

import { safeRedirectPath } from "@/lib/auth/routes";

import { controlCenterEntryEnabled, parseRememberedWorkspace, resolveWorkspaceEntry, workspaceHomePath } from "./entry";

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const C = "33333333-3333-4333-8333-333333333333";
const ws = (...ids: string[]) => ids.map((id) => ({ id }));

describe("resolveWorkspaceEntry", () => {
  it("0 workspaces -> create/help, even with a remembered default", () => {
    expect(resolveWorkspaceEntry({ workspaces: [], remembered: A, enabled: true })).toEqual({ kind: "create" });
  });
  it("1 workspace -> enters directly", () => {
    expect(resolveWorkspaceEntry({ workspaces: ws(A), remembered: null, enabled: true })).toEqual({ kind: "enter", workspaceId: A, reason: "single" });
  });
  it("1 workspace ignores a stale remembered id of another workspace", () => {
    expect(resolveWorkspaceEntry({ workspaces: ws(A), remembered: B, enabled: true })).toMatchObject({ kind: "enter", workspaceId: A });
  });
  it("N workspaces + valid remembered default -> enters it", () => {
    expect(resolveWorkspaceEntry({ workspaces: ws(A, B), remembered: B, enabled: true })).toEqual({ kind: "enter", workspaceId: B, reason: "remembered" });
  });
  it("N workspaces without default -> picker", () => {
    expect(resolveWorkspaceEntry({ workspaces: ws(A, B), remembered: undefined, enabled: true })).toEqual({ kind: "picker", reason: "multiple" });
  });
  it("revoked default (membership gone) -> picker, never enters", () => {
    expect(resolveWorkspaceEntry({ workspaces: ws(A, B), remembered: C, enabled: true })).toEqual({ kind: "picker", reason: "no-valid-default" });
  });
  it("malformed/malicious default values are ignored", () => {
    for (const bad of ["../x", "//evil.com", "javascript:alert(1)", "", 42, null, A.toUpperCase() + "x"]) {
      expect(resolveWorkspaceEntry({ workspaces: ws(A, B), remembered: bad, enabled: true }).kind).toBe("picker");
    }
  });
  it("flag off keeps the legacy dashboard list; forced picker too", () => {
    expect(resolveWorkspaceEntry({ workspaces: ws(A), remembered: A, enabled: false })).toEqual({ kind: "picker", reason: "disabled" });
    expect(resolveWorkspaceEntry({ workspaces: ws(A), remembered: A, enabled: true, forcePicker: true })).toEqual({ kind: "picker", reason: "forced" });
  });
});

describe("helpers", () => {
  it("flag is on unless exactly 'off'", () => {
    expect(controlCenterEntryEnabled(undefined)).toBe(true);
    expect(controlCenterEntryEnabled("on")).toBe(true);
    expect(controlCenterEntryEnabled("off")).toBe(false);
    expect(controlCenterEntryEnabled(" OFF ")).toBe(false);
  });
  it("parseRememberedWorkspace accepts only uuids", () => {
    expect(parseRememberedWorkspace(A)).toBe(A);
    expect(parseRememberedWorkspace("abc")).toBeNull();
  });
  it("home path is internal and survives safeRedirectPath; malicious next is rejected", () => {
    const path = workspaceHomePath(A);
    expect(safeRedirectPath(path)).toBe(path);
    expect(safeRedirectPath("//evil.com/w/x")).toBe("/dashboard");
    expect(safeRedirectPath("https://evil.com")).toBe("/dashboard");
    expect(safeRedirectPath("/\\evil.com")).toBe("/dashboard");
  });
  it("a workspace the user is not a member of is never returned (unauthorized id absent from membership list)", () => {
    const decision = resolveWorkspaceEntry({ workspaces: ws(A, B), remembered: C, enabled: true });
    expect(decision.kind).not.toBe("enter");
  });
});
