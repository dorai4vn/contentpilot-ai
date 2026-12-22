import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), listHubs: vi.fn(), authorized: vi.fn(), get: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("NEXT_NOT_FOUND"); } }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/hubs/queries", () => ({ listHubs: mocks.listHubs }));
vi.mock("@/lib/channel-automation/queries", () => ({ listAuthorizedHubs: mocks.authorized }));
vi.mock("@/lib/analytics/queries", () => ({ getDeliveryAnalytics: mocks.get, getAnalyticsRequestDay: () => "2026-12-22" }));

import { CH, HUB, WS, payload } from "@/lib/analytics/fixtures";
import { deliveryAnalyticsSchema } from "@/lib/validation/analytics";

import AnalyticsPage from "./page";

const HUB2 = "66666666-6666-4666-8666-666666666666";
const render = async (sp: Record<string, string> = {}) => renderToStaticMarkup(await AnalyticsPage({ params: Promise.resolve({ workspaceId: WS }), searchParams: Promise.resolve(sp) } as never));
const data = (over: Record<string, unknown> = {}) => deliveryAnalyticsSchema.parse(payload(over));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "owner" } });
  mocks.listHubs.mockResolvedValue([{ id: HUB, name: "Tennis", status: "active", inert: true }, { id: HUB2, name: "Golf", status: "active", inert: true }]);
  mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "manager" }]);
  mocks.get.mockResolvedValue(data());
});

describe("Analytics page", () => {
  it("no authorized HUB => 404; unauthorized hub param => 404 (no hint)", async () => {
    mocks.authorized.mockResolvedValue([]);
    await expect(render()).rejects.toThrow("NEXT_NOT_FOUND");
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "manager" }]);
    await expect(render({ hub: HUB2 })).rejects.toThrow("NEXT_NOT_FOUND");
    await expect(render({ hub: "x" })).rejects.toThrow("NEXT_NOT_FOUND");
  });
  it("renders lineage, unverified coverage, snapshot vs window, attempts separate, historical brand, manager mode and unavailable list; never 'ok'/rate/cost", async () => {
    const html = await render();
    expect(html).toContain('data-testid="an-coverage-status"');
    expect(html).toContain("Chưa xác minh");
    expect(html).toContain("observed_rows");
    expect(html).toContain('data-testid="an-snapshot"');
    expect(html).toContain("không theo khoảng ngày");
    expect(html).toContain('data-testid="an-attempts"');
    expect(html).toContain("không cộng với nhau");
    expect(html).toContain("lịch sử");
    expect(html).toContain("(không có brand)");
    expect(html).toContain('data-testid="an-semi"');
    expect(html).toContain("không có nghĩa là Auto");
    expect(html).toContain("Chi phí tiền tệ");
    expect(html).not.toMatch(/tỷ lệ thành công:\s*\d|\d+%|\$\d/i);
    expect(mocks.get).toHaveBeenCalledTimes(1);
  });
  it("no_data shows '—' (unknown), not 0", async () => {
    mocks.get.mockResolvedValue(data({ coverage: { ...payload().coverage, status: "no_data", observed_from: null, observed_to: null } }));
    const html = await render();
    expect(html).toContain("Không có dữ liệu");
    expect(html).toMatch(/data-testid="an-confirmed">—</);
    expect(html).not.toMatch(/data-testid="an-confirmed">0</);
  });
  it("partial coverage warns; viewer gets restricted mode and no semi/unprovable numbers", async () => {
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "viewer" }]);
    mocks.get.mockResolvedValue(data({ coverage: { ...payload().coverage, status: "partial" }, mode: { semi_authorized: null, unprovable: null, restricted: true } }));
    const html = await render();
    expect(html).toContain("Một phần");
    expect(html).toContain('data-testid="an-mode-restricted"');
    expect(html).not.toContain('data-testid="an-semi"');
  });
  it("RPC failure => generic error, no data", async () => {
    mocks.get.mockRejectedValue(new Error("Could not load analytics"));
    const html = await render();
    expect(html).toContain('data-testid="an-error"');
    expect(html).not.toContain('data-testid="an-view"');
  });
  it("invalid filters => warning + defaults; valid filters reach the DAL and are retained in channel/pagination/HUB links", async () => {
    await render({ from: "2026-02-30", to: "x", platform: "zzz" });
    expect(mocks.get).toHaveBeenLastCalledWith(WS, HUB, expect.objectContaining({ platform: null, page: 1 }));
    expect((await render({ from: "2026-02-30" }))).toContain('data-testid="an-invalid"');
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "manager" }, { id: HUB2, name: "Golf", role: "viewer" }]);
    mocks.get.mockResolvedValue(data({ by_channel: { page: 2, has_more: true, rows: payload().by_channel.rows }, coverage: { ...payload().coverage, scope: { hub_id: HUB, platform: "telegram", channel_id: null } } }));
    const html = await render({ from: "2026-12-10", to: "2026-12-20", platform: "telegram", page: "2" });
    expect(mocks.get).toHaveBeenLastCalledWith(WS, HUB, { from: "2026-12-10", to: "2026-12-20", platform: "telegram", channel: null, page: 2 });
    expect(html).toContain(`channel=${CH}`);
    expect(html).toContain("platform=telegram");
    expect(html).toContain("page=3");
    expect(html).toContain(`hub=${HUB2}`);
    expect(html).not.toMatch(new RegExp(`hub=${HUB2}[^"]*channel=`));
  });
  it("channel filter: shows clear link and hidden field; empty channel list => empty state", async () => {
    mocks.get.mockResolvedValue(data({ by_channel: { page: 1, has_more: false, rows: [] }, coverage: { ...payload().coverage, scope: { hub_id: HUB, platform: null, channel_id: CH } } }));
    const html = await render({ channel: CH });
    expect(html).toContain('data-testid="an-clear-channel"');
    expect(html).toContain(`name="channel" value="${CH}"`);
    expect(html).toContain("Không có kênh trong phạm vi");
  });
});
