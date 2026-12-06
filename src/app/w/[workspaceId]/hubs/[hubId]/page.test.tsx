import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), getHub: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("NEXT_NOT_FOUND"); } }));
vi.mock("../../../_lib/load", async () => {
  const { uuidSchema } = await import("@/lib/validation/content");
  return { loadWorkspace: mocks.loadWorkspace, routeId: (v: string) => { if (!uuidSchema.safeParse(v).success) throw new Error("NEXT_NOT_FOUND"); return v; } };
});
vi.mock("@/lib/hubs/queries", () => ({ getHub: mocks.getHub }));

import { contentPermissions } from "@/lib/content/permissions";

import HubPage from "./page";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const hub = (o = {}) => ({ id: HUB, workspaceId: WS, projectId: "p", name: "Tennis", slug: "tennis", description: null, status: "active", inert: true, createdAt: "", ...o });
const render = async (hubId = HUB) => renderToStaticMarkup(await HubPage({ params: Promise.resolve({ workspaceId: WS, hubId }) } as never));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "member" }, permissions: contentPermissions("member") });
});

describe("HUB page", () => {
  it("looks the HUB up by (workspace, id) and shows the honest inert state", async () => {
    mocks.getHub.mockResolvedValue(hub());
    const html = await render();
    expect(mocks.getHub).toHaveBeenCalledWith(WS, HUB);
    expect(html).toContain("hub-inert-state");
    expect(html).toContain("Chưa có đích đăng đủ điều kiện");
    expect(html).not.toContain("Quản lý HUB trong Cài đặt");
  });
  it("is a 404 for an unknown / foreign / hidden-archived HUB and malformed ids", async () => {
    mocks.getHub.mockResolvedValue(null);
    await expect(render()).rejects.toThrow("NEXT_NOT_FOUND");
    await expect(render("bad")).rejects.toThrow("NEXT_NOT_FOUND");
  });
  it("marks archived HUBs and keeps the Football HUB pointing to the existing Newsroom", async () => {
    mocks.getHub.mockResolvedValue(hub({ status: "archived" }));
    expect(await render()).toContain("hub-archived");
    // Active inert route is not marked archived; archived route shows the notice and never offers the inert "active" badge.
    mocks.getHub.mockResolvedValue(hub());
    expect(await render()).not.toContain("hub-archived");
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "admin" }, permissions: contentPermissions("admin") });
    mocks.getHub.mockResolvedValue(hub({ status: "archived" }));
    const archivedHtml = await render();
    expect(archivedHtml).toContain("Đã lưu trữ");
    expect(archivedHtml).not.toContain("Chưa kích hoạt");
    expect(archivedHtml).toContain("Quản lý HUB trong Cài đặt");
    // Responsive grid for the state cards.
    mocks.getHub.mockResolvedValue(hub());
    expect(await render()).toContain("sm:grid-cols-2");
    mocks.getHub.mockResolvedValue(hub({ inert: false }));
    const html = await render();
    expect(html).toContain(`/w/${WS}/news`);
    expect(html).not.toContain("hub-inert-state");
  });
});
