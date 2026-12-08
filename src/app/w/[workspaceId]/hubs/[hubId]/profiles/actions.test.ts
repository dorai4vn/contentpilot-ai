import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  loadWorkspace: vi.fn(), createProfile: vi.fn(), saveRevision: vi.fn(), getProfile: vi.fn(), currentRules: vi.fn(), toggleRule: vi.fn(),
  setHubEditorialDisabled: vi.fn(), restoreDefaults: vi.fn(), assignBrand: vi.fn(), setProfileStatus: vi.fn(), revalidatePath: vi.fn(),
}));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));
vi.mock("../../../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/content-profiles/queries", () => ({
  createProfile: mocks.createProfile, saveRevision: mocks.saveRevision, getProfile: mocks.getProfile, currentRules: mocks.currentRules, toggleRule: mocks.toggleRule,
  setHubEditorialDisabled: mocks.setHubEditorialDisabled, restoreDefaults: mocks.restoreDefaults, assignBrand: mocks.assignBrand, setProfileStatus: mocks.setProfileStatus,
}));

import { assignBrandAction, createProfileAction, hubEditorialAction, restoreDefaultsAction, saveProfileAction, toggleRuleAction } from "./actions";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const PROFILE = "44444444-4444-4444-8444-444444444444";
const form = (o: Record<string, string>) => { const f = new FormData(); for (const [k, v] of Object.entries(o)) f.set(k, v); return f; };
const prev = { schema: 1, fields: { tone: { value: "energetic", mandatory: true, enabled: true }, hook: { value: "fact", mandatory: false, enabled: false }, cta: { value: "soft", mandatory: false, enabled: true } } };

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "admin" } });
  mocks.getProfile.mockResolvedValue({ id: PROFILE, currentRevision: 3, status: "active", scope: "platform" });
  mocks.currentRules.mockResolvedValue(prev);
  mocks.saveRevision.mockResolvedValue({ value: 4 });
  mocks.createProfile.mockResolvedValue({ value: PROFILE });
  mocks.toggleRule.mockResolvedValue({ value: 4 });
});

describe("content profile actions", () => {
  it("validates scope/target before any database call", async () => {
    expect((await createProfileAction(WS, HUB, {}, form({ scope: "platform", name: "x" }))).error).toBeTruthy();
    expect((await createProfileAction(WS, HUB, {}, form({ scope: "brand", brandKey: "Bad Brand", name: "x" }))).error).toBeTruthy();
    expect(mocks.createProfile).not.toHaveBeenCalled();
    expect((await createProfileAction(WS, HUB, {}, form({ scope: "platform", platform: "telegram", name: "TG", usePreset: "on" }))).ok).toBe(true);
    expect(mocks.createProfile).toHaveBeenCalledWith(WS, HUB, { scope: "platform", platform: "telegram", brandKey: null, channelId: null, name: "TG", usePreset: true });
  });
  it("save keeps Owner-controlled entries (mandatory / disabled) from the server copy, never from the browser", async () => {
    const r = await saveProfileAction(WS, HUB, PROFILE, 3, {}, form({ f_tone: "careful", f_hook: "question", f_cta: "direct", f_target_length: "500" }));
    expect(r.ok).toBe(true);
    const sent = mocks.saveRevision.mock.calls[0][4];
    expect(sent.fields.tone).toEqual({ value: "energetic", mandatory: true, enabled: true });
    expect(sent.fields.hook).toEqual({ value: "fact", mandatory: false, enabled: false });
    expect(sent.fields.cta).toEqual({ value: "direct", mandatory: false, enabled: true });
    expect(sent.fields.target_length).toEqual({ value: 500, mandatory: false, enabled: true });
  });
  it("an empty ordinary field removes it; invalid values are rejected before the database", async () => {
    await saveProfileAction(WS, HUB, PROFILE, 3, {}, form({ f_cta: "" }));
    expect(mocks.saveRevision.mock.calls[0][4].fields.cta).toBeUndefined();
    mocks.saveRevision.mockClear();
    expect((await saveProfileAction(WS, HUB, PROFILE, 3, {}, form({ f_target_length: "99999" }))).error).toBeTruthy();
    expect((await saveProfileAction(WS, HUB, PROFILE, 3, {}, form({ f_format: "html" }))).error).toBeTruthy();
    expect(mocks.saveRevision).not.toHaveBeenCalled();
  });
  it("a stale form revision is a conflict without calling the RPC; a database conflict maps to a safe message", async () => {
    expect((await saveProfileAction(WS, HUB, PROFILE, 2, {}, form({ f_cta: "none" }))).error).toMatch(/thay đổi/);
    expect(mocks.saveRevision).not.toHaveBeenCalled();
    mocks.saveRevision.mockResolvedValue({ error: "conflict" });
    expect((await saveProfileAction(WS, HUB, PROFILE, 3, {}, form({ f_cta: "none" }))).error).toMatch(/thay đổi/);
  });
  it("database denial (Admin attempting Owner-only toggles) is reported generically without leaking details", async () => {
    mocks.toggleRule.mockResolvedValue({ error: "forbidden" });
    const r = await toggleRuleAction(WS, HUB, PROFILE, 3, "tone", "enabled", false);
    expect(r.error).toMatch(/Owner/);
    expect((await toggleRuleAction(WS, HUB, PROFILE, 3, "__proto__", "enabled", false)).error).toBeTruthy();
  });
  it("bulk disable and restore defaults require explicit confirmation; re-enabling does not", async () => {
    mocks.setHubEditorialDisabled.mockResolvedValue({ value: 2 });
    mocks.restoreDefaults.mockResolvedValue({ value: 5 });
    expect((await hubEditorialAction(WS, HUB, 1, true, {}, form({}))).error).toMatch(/xác nhận/);
    expect(mocks.setHubEditorialDisabled).not.toHaveBeenCalled();
    expect((await hubEditorialAction(WS, HUB, 1, true, {}, form({ confirm: "on" }))).ok).toBe(true);
    expect((await hubEditorialAction(WS, HUB, 2, false, {}, form({}))).ok).toBe(true);
    expect((await restoreDefaultsAction(WS, HUB, PROFILE, 3, {}, form({}))).error).toMatch(/xác nhận/);
    expect(mocks.restoreDefaults).not.toHaveBeenCalled();
    expect((await restoreDefaultsAction(WS, HUB, PROFILE, 3, {}, form({ confirm: "on" }))).ok).toBe(true);
  });
  it("brand assignment validates the key and allows clearing", async () => {
    mocks.assignBrand.mockResolvedValue({});
    expect((await assignBrandAction(WS, HUB, PROFILE, {}, form({ brandKey: "Bad Key!" }))).error).toBeTruthy();
    expect((await assignBrandAction(WS, HUB, PROFILE, {}, form({ brandKey: "acme" }))).ok).toBe(true);
    expect((await assignBrandAction(WS, HUB, PROFILE, {}, form({ brandKey: "" }))).ok).toBe(true);
    expect(mocks.assignBrand).toHaveBeenLastCalledWith(WS, HUB, PROFILE, null);
  });
});
