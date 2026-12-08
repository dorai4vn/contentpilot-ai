import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), createHub: vi.fn(), updateHub: vi.fn(), archiveHub: vi.fn(), revalidatePath: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/hubs/queries", () => ({ createHub: mocks.createHub, updateHub: mocks.updateHub, archiveHub: mocks.archiveHub }));

import { contentPermissions } from "@/lib/content/permissions";

import { archiveHubAction, createHubAction, updateHubAction } from "./hub-actions";
import { HubManagement } from "./hub-management";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const form = (o: Record<string, string>) => { const f = new FormData(); for (const [k, v] of Object.entries(o)) f.set(k, v); return f; };
const as = (role: "owner" | "admin" | "member") =>
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role }, permissions: contentPermissions(role) });

beforeEach(() => {
  vi.clearAllMocks();
  mocks.createHub.mockResolvedValue({ id: HUB });
  mocks.updateHub.mockResolvedValue({});
  mocks.archiveHub.mockResolvedValue({});
});

describe("HUB actions", () => {
  it.each(["owner", "admin"] as const)("%s creates a HUB with a derived slug", async (role) => {
    as(role);
    expect(await createHubAction(WS, {}, form({ name: "Tennis HUB" }))).toEqual({ ok: true });
    expect(mocks.createHub).toHaveBeenCalledWith(WS, { name: "Tennis HUB", slug: "tennis-hub", description: null });
    expect(mocks.revalidatePath).toHaveBeenCalledWith(`/w/${WS}`, "layout");
  });

  it("denies members on every write without touching the database", async () => {
    as("member");
    expect((await createHubAction(WS, {}, form({ name: "X" }))).error).toMatch(/Chủ sở hữu/);
    expect((await updateHubAction(WS, HUB, {}, form({ name: "X" }))).error).toMatch(/Chủ sở hữu/);
    expect((await archiveHubAction(WS, HUB)).error).toMatch(/Chủ sở hữu/);
    expect(mocks.createHub).not.toHaveBeenCalled();
    expect(mocks.updateHub).not.toHaveBeenCalled();
    expect(mocks.archiveHub).not.toHaveBeenCalled();
  });

  it("propagates notFound for outsiders / foreign workspaces", async () => {
    mocks.loadWorkspace.mockRejectedValue(new Error("NEXT_NOT_FOUND"));
    await expect(createHubAction(WS, {}, form({ name: "X" }))).rejects.toThrow("NEXT_NOT_FOUND");
    await expect(archiveHubAction(WS, HUB)).rejects.toThrow("NEXT_NOT_FOUND");
    expect(mocks.createHub).not.toHaveBeenCalled();
  });

  it("validates input and ids before any database call", async () => {
    as("owner");
    expect((await createHubAction(WS, {}, form({ name: "  " }))).error).toBeTruthy();
    expect((await createHubAction(WS, {}, form({ name: "Ok", slug: "Bad Slug" }))).error).toBeTruthy();
    expect((await updateHubAction(WS, "not-a-uuid", {}, form({ name: "Ok" }))).error).toBeTruthy();
    expect((await archiveHubAction(WS, "not-a-uuid")).error).toBeTruthy();
    expect(mocks.createHub).not.toHaveBeenCalled();
    expect(mocks.updateHub).not.toHaveBeenCalled();
    expect(mocks.archiveHub).not.toHaveBeenCalled();
  });

  it("scopes writes to the verified workspace id and returns generic messages", async () => {
    as("admin");
    mocks.archiveHub.mockResolvedValue({ error: "invalid" });
    const res = await archiveHubAction(WS, HUB);
    expect(mocks.archiveHub).toHaveBeenCalledWith(WS, HUB);
    expect(res.error).toMatch(/Football hiện hữu/);
    mocks.createHub.mockResolvedValue({ error: "duplicate" });
    expect((await createHubAction(WS, {}, form({ name: "Tennis" }))).error).toMatch(/đã tồn tại/);
    mocks.createHub.mockResolvedValue({ error: "failed" });
    expect((await createHubAction(WS, {}, form({ name: "Tennis" }))).error).toBe("Không thể lưu HUB. Vui lòng thử lại.");
  });
});

describe("HubManagement", () => {
  const hubs = [
    { id: "a", name: "Football", slug: "football", description: null, status: "active" as const, inert: false },
    { id: "b", name: "Tennis", slug: "tennis", description: null, status: "active" as const, inert: true },
    { id: "c", name: "Cũ", slug: "cu", description: null, status: "archived" as const, inert: true },
  ];
  it("shows honest states; Football cannot be archived; archived has no actions", () => {
    const html = renderToStaticMarkup(<HubManagement workspaceId={WS} hubs={hubs} canManage />);
    expect(html).toContain("HUB đang hoạt động");
    expect(html).toContain("Auto Post: chưa bật");
    expect(html).toContain("Đã lưu trữ");
    expect(html.match(/data-testid="hub-archive"/g)).toHaveLength(1);
    // Football is protected from editing (its legacy project name is never rewritten); other active HUBs stay editable.
    expect(html.match(/data-testid="hub-edit"/g)).toHaveLength(1);
    expect(html).toContain(`href="/w/${WS}/news"`);
    expect(html).toContain(`href="/w/${WS}/hubs/b"`);
    expect(html).toContain("data-testid=\"hub-create-form\"");
  });
  it("uses the approved copy, shows Football HUB without slugs, and hides technical jargon", () => {
    const html = renderToStaticMarkup(<HubManagement workspaceId={WS} hubs={hubs} canManage />);
    expect(html).toContain("Quản lý HUB");
    expect(html).toContain("Tạo và quản lý các HUB nội dung theo từng chủ đề.");
    expect(html).toContain("HUB mới chưa được cấu hình kênh và đăng bài tự động.");
    expect(html).toContain("Football HUB");
    expect(html).toContain("Quản lý và đăng tải tin tức bóng đá.");
    expect(html).toContain('placeholder="Ví dụ: eSports, Showbiz, Phim ảnh"');
    expect(html).toContain('placeholder="Tự động tạo từ tên HUB"');
    expect(html).toContain('placeholder="Mô tả chủ đề và định hướng nội dung"');
    const text = html.replace(/<script[\s\S]*?<\/script>/g, " ").replace(/<[^>]+>/g, " ");
    expect(text).not.toMatch(/\bfootball\b|\btennis\b|credential|worker|inert|RSS|bước sau/);
    expect(text).toContain("Football HUB");
  });
  it("describes the actual per-HUB authorization (no obsolete workspace-only claim) and stays responsive", () => {
    const html = renderToStaticMarkup(<HubManagement workspaceId={WS} hubs={hubs} canManage />);
    expect(html).toContain("hub-access-note");
    expect(html).toContain("chỉ quản lý kênh của HUB được Chủ sở hữu cấp quyền");
    expect(html).toContain("leading-[1.5]");
    expect(html).not.toContain("chưa phải ranh giới phân quyền riêng");
    expect(html).not.toMatch(/Quyền truy cập theo không gian làm việc: mọi thành viên/);
    // Layout uses stacking/wrapping utilities only (no fixed widths) so it fits mobile and desktop; no dark-only colors.
    expect(html).toMatch(/sm:grid-cols-2|flex-wrap|space-y-/);
    expect(html).not.toMatch(/\bw-\[\d+px\]/);
  });
  it("is read-only for members", () => {
    const html = renderToStaticMarkup(<HubManagement workspaceId={WS} hubs={hubs} canManage={false} />);
    expect(html).not.toContain("hub-create-form");
    expect(html).not.toContain("hub-edit\"");
    expect(html).toContain("Chỉ Chủ sở hữu");
  });
});
