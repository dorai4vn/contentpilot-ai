import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), listHubs: vi.fn(), authorized: vi.fn(), rows: vi.fn(), groups: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("NEXT_NOT_FOUND"); } }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/hubs/queries", () => ({ listHubs: mocks.listHubs }));
vi.mock("@/lib/channel-automation/queries", () => ({ listAuthorizedHubs: mocks.authorized, listAutomationRows: mocks.rows, listGroupOptions: mocks.groups, GROUP_OPTIONS_MAX: 100, saveChannelConfig: vi.fn() }));
vi.mock("./actions", () => ({ saveChannelAutomationAction: vi.fn(), setStopAction: vi.fn(), bulkApplyAction: vi.fn() }));

import ChannelAutomationPage from "./page";

const WS = "22222222-2222-4222-8222-222222222222";
const G = "55555555-5555-4555-8555-555555555555";
const HUB = "33333333-3333-4333-8333-333333333333";
const row = { id: "44444444-4444-4444-8444-444444444444", name: "Kênh A", platform: "telegram", status: "active", enabled: true, credentialStatus: "active",
  config: { participates: true, configured_mode: "auto", auto_persistent_opt_in: false, window_start_min: null, window_end_min: null, days_mask: 0, min_gap_minutes: 60, daily_quota: 5, version: 2 },
  stop: { hub: true, group: false, channel: false }, effective: null, channelStop: { scopeId: "44444444-4444-4444-8444-444444444444", active: false, version: 1, reasonCode: null, setAt: "2026-12-19T00:00:00Z" } };
const hubStop = { scopeId: "33333333-3333-4333-8333-333333333333", active: true, version: 2, reasonCode: "incident", setAt: "2026-12-19T00:00:00Z" };
const render = async (sp: Record<string, string> = {}) => renderToStaticMarkup(await ChannelAutomationPage({ params: Promise.resolve({ workspaceId: WS }), searchParams: Promise.resolve(sp) } as never));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "owner" } });
  mocks.listHubs.mockResolvedValue([{ id: HUB, name: "Tennis", status: "active", inert: true }]);
  mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "manager" }]);
  mocks.rows.mockResolvedValue({ items: [row], hasMore: true, hubStop });
  mocks.groups.mockResolvedValue({ options: [{ id: G, name: "Nhóm Một" }], truncated: false });
});

describe("Channel Automation page", () => {
  it("renders the three separate layers; configured Auto + stop => Blocked, no 'running'", async () => {
    const html = await render();
    expect(html).toContain('data-testid="ca-layer-config"');
    expect(html).toContain('data-testid="ca-layer-effective"');
    expect(html).toContain('data-testid="ca-layer-blocks"');
    expect(html).toContain("Hiệu lực: Bị chặn");
    expect(html).toContain("Bị chặn bởi Emergency Stop HUB");
    expect(html).toContain("Auto có thời hạn");
    expect(html).not.toMatch(/đang chạy/i);
    expect(html).toContain("Trang sau");
    expect(html).toContain("Mở trong Channel Management");
  });
  it("group + parent-stop filters: controls render, reach the page query, and survive pagination links", async () => {
    const html = await render({ group: G, parent: "blocked", q: "kenh" });
    expect(html).toContain('data-testid="ca-filter-group"');
    expect(html).toContain("Nhóm Một");
    expect(html).toContain('data-testid="ca-filter-parent"');
    expect(mocks.rows).toHaveBeenCalledWith(WS, HUB, 1, expect.objectContaining({ group: G, parent: "blocked", q: "kenh" }));
    expect(html).toContain(`group=${G}`);
    expect(html).toContain("parent=blocked");
  });
  it("an invalid group/parent value is passed on as 'invalid' (the query refuses it) and an unreadable group list says so", async () => {
    mocks.rows.mockRejectedValue(new Error("Could not load channels"));
    mocks.groups.mockResolvedValue(null);
    const html = await render({ group: "not-a-uuid", parent: "x" });
    expect(mocks.rows).toHaveBeenCalledWith(WS, HUB, 1, expect.objectContaining({ group: "invalid", parent: "invalid" }));
    expect(html).toContain('data-testid="ca-error"');
    expect(html).toContain("Không đọc được danh sách nhóm");
    expect(html).not.toContain('data-testid="ca-bulk"');
  });
  it("empty HUB page still renders the HUB stop control", async () => {
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    const html = await render();
    expect(html).toContain("Chưa có kênh");
    expect(html).toContain('data-testid="ca-hub-stop"');
    expect(html).toContain("Stop HUB");
  });
  it("empty non-first page keeps the previous-page escape and no bulk bar", async () => {
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    const html = await render({ page: "3" });
    expect(html).toContain('data-testid="ca-empty-page"');
    expect(html).toContain('data-testid="ca-pagination"');
    expect(html).toContain("page=2");
    expect(html).not.toContain('data-testid="ca-bulk"');
  });
  it("bulk checkbox carries the displayed config version (stale page => RPC conflict, not a silent re-base)", async () => {
    const html = await render();
    expect(html).toContain(`value="${row.id}|2"`);
  });
  it("viewer is read-only: no form/controls, notice shown", async () => {
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "viewer" }]);
    const html = await render();
    expect(html).toContain('data-testid="ca-readonly"');
    expect(html).not.toMatch(/<form[^>]*aria-label="(Cấu hình|Áp dụng)/); // the GET search/filter form is read-only and allowed
    expect(html).not.toContain("Lưu cấu hình");
  });
  it("manager (non-Owner) is not offered Auto; no channel CRUD/credential controls exist", async () => {
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "admin" } });
    mocks.rows.mockResolvedValue({ items: [{ ...row, config: { ...row.config, configured_mode: "semi" } }], hasMore: false });
    const html = await render();
    expect(html).toContain("Lưu cấu hình");
    // The read-only Mode filter legitimately lists Auto; only the editable per-channel config form must not offer it.
    const configForms = html.match(/<form[^>]*aria-label="Cấu hình[\s\S]*?<\/form>/g) ?? [];
    expect(configForms.length).toBeGreaterThan(0);
    for (const f of configForms) expect(f).not.toContain('value="auto"');
    expect(html).toContain('<option value="auto"'); // filter still lets managers view Auto rows
    expect(html).not.toMatch(/token|credential-input|Thêm kênh/i);
  });
  it("empty and error states; 404 without HUB access or for an unauthorized ?hub=", async () => {
    mocks.rows.mockResolvedValueOnce({ items: [], hasMore: false });
    expect(await render()).toContain("Chưa có kênh");
    mocks.rows.mockRejectedValueOnce(new Error("db detail"));
    const err = await render();
    expect(err).toContain('data-testid="ca-error"');
    expect(err).not.toContain("db detail");
    await expect(render({ hub: "55555555-5555-4555-8555-555555555555" })).rejects.toThrow("NEXT_NOT_FOUND");
    mocks.authorized.mockResolvedValue([]);
    await expect(render()).rejects.toThrow("NEXT_NOT_FOUND");
  });

  it("Checkpoint B: HUB stop is clearable only by the Owner, channel stop settable by manager, current-page bulk + approvals link", async () => {
    const owner = await render();
    expect(owner).toContain('data-testid="ca-stop-hub"');
    expect(owner).toContain("Gỡ Stop");
    expect(owner).toContain("Đặt Stop");
    expect(owner).toContain('data-testid="ca-bulk"');
    expect(owner).toContain("tối đa 50");
    expect(owner).not.toMatch(/chọn tất cả|select all/i);
    expect(owner).toContain('data-testid="ca-open-approvals"');
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "editor" } });
    const manager = await render();
    expect(manager).not.toContain("Gỡ Stop");
    expect(manager).toContain("Chỉ Owner gỡ được Stop này.");
  });
  it("OD-3: HUB Stop set/clear is Owner-only; manager/viewer see none (channel scope unaffected)", async () => {
    const hubBlock = (h: string) => h.slice(h.indexOf('data-testid="ca-hub-stop"'), h.indexOf('data-testid="ca-hub-stop"') + 1500);
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop: { ...hubStop, active: false } });
    expect(hubBlock(await render())).toContain("Đặt Stop");
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    expect(hubBlock(await render())).toContain("Gỡ Stop");
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "editor" } });
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop: { ...hubStop, active: false } });
    const inactive = hubBlock(await render());
    expect(inactive).not.toContain("Đặt Stop");
    expect(inactive).not.toContain("Gỡ Stop");
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    const active = hubBlock(await render());
    expect(active).not.toContain("Gỡ Stop");
    expect(active).toContain("Chỉ Owner gỡ được Stop này.");
    mocks.rows.mockResolvedValue({ items: [row], hasMore: false, hubStop });
    expect(await render()).toContain("Đặt Stop"); // manager keeps channel-scope control
  });
  it("links to the CP08 queue view; mobile/desktop structure: stacked list, >=44px targets, dark classes", async () => {
    const html = await render();
    expect(html).toContain("/approvals?view=cp08");
    expect(html).toContain('data-testid="ca-list"');
    expect(html).toContain("min-h-11");
    expect(html).toContain("dark:");
    expect(html).not.toMatch(/<table/);
  });
  it("viewer: no stop/bulk/select controls (read-only)", async () => {
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "viewer" }]);
    const html = await render();
    expect(html).not.toContain("Đặt Stop");
    expect(html).not.toContain('data-testid="ca-bulk"');
    expect(html).not.toContain("ca-select-");
  });
  it("search/filters: validated, passed to the query, preserved on pagination + HUB links; bad values ignored", async () => {
    const html = await render({ q: "a%b", platform: "bogus", mode: "semi", page: "2" });
    expect(mocks.rows).toHaveBeenLastCalledWith(WS, HUB, 2, expect.objectContaining({ q: "a b", mode: "semi" }));
    expect(mocks.rows.mock.calls.at(-1)?.[3].platform).toBeUndefined();
    expect(html).toContain('data-testid="ca-filters"');
    expect(html).toContain("q=a+b");
    expect(html).toContain("mode=semi");
    expect(html).not.toContain("bogus");
    expect(html).toContain("page=3"); // next link keeps the filters
    expect(html).toContain("không bao giờ là “không bị chặn”"); // parent-stop semantics are explained (unknown is never not-blocked)
    expect(html).toContain('name="health"');
  });
  it("filtered empty page 1 says no match (not 'Chưa có kênh'); empty page>1 keeps the escape with filters", async () => {
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    expect(await render({ q: "zzz" })).toContain("Không có kênh khớp bộ lọc");
    const p3 = await render({ q: "zzz", page: "3" });
    expect(p3).toContain("page=2");
    expect(p3).toContain("q=zzz");
  });
  it("mobile bulk sheet: one #ca-bulk form, toggle with aria-expanded/controls, >=44px, dark classes", async () => {
    const html = await render();
    expect(html.match(/\sid="ca-bulk"/g)).toHaveLength(1); // real id attribute only, not data-testid="ca-bulk"
    expect(html.match(/\saria-controls="ca-bulk"/g)).toHaveLength(1);
    expect(html).toContain('data-testid="ca-bulk-toggle"');
    expect(html).toContain('aria-expanded="false"');
    expect(html).toContain('aria-controls="ca-bulk"');
    expect(html).toContain("sm:hidden");
    expect(html).toContain("dark:bg-slate-900");
  });
  it("unreadable hub stop => 'không xác định', no control", async () => {
    mocks.rows.mockResolvedValue({ items: [row], hasMore: false, hubStop: null });
    expect(await render()).toContain('data-testid="ca-stop-hub-unknown"');
  });
});
