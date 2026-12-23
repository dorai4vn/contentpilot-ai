import { CalendarClock } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { stopKey } from "@/lib/channel-automation/layers";
import { GROUP_OPTIONS_MAX, listAuthorizedHubs, listAutomationRows, listGroupOptions } from "@/lib/channel-automation/queries";
import { hubDisplayName } from "@/lib/hubs/display";
import { listHubs } from "@/lib/hubs/queries";
import { automationFiltersSchema, automationPageSchema } from "@/lib/validation/channel-automation";
import { uuidSchema } from "@/lib/validation/content";

import { ModuleHeader, globalModuleCrumbs } from "../../_components/module-header";
import { EmptyState, Notice, buttonClass, inputClass, segmentClass } from "../../_components/ui";
import { loadWorkspace } from "../../_lib/load";
import { BulkBar } from "./bulk-bar";
import { ChannelRow } from "./channel-row";
import { StopControl } from "./stop-control";

export const metadata: Metadata = { title: "Channel Automation" };

const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
/**
 * CP08 Phase 7 (#163): per-channel automation configuration. Read-only for viewers, writes via the Phase 3 RPC (manager; Owner for Auto).
 * No HUB access => 404 (no hint that the HUB exists). Channel lifecycle/credentials/groups stay in Channel Management.
 */
export default async function ChannelAutomationPage({ params, searchParams }: PageProps<"/w/[workspaceId]/channel-automation">) {
  const { workspaceId } = await params;
  const sp = await searchParams;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/channel-automation`);
  const hubs = (await listHubs(workspace.id)).filter((h) => h.status === "active");
  const allowed = await listAuthorizedHubs(workspace.id, hubs);
  if (allowed.length === 0) notFound();
  const hubParam = first(sp.hub);
  const wanted = hubParam === undefined ? allowed[0] : allowed.find((h) => uuidSchema.safeParse(hubParam).success && h.id === hubParam);
  if (!wanted) notFound();
  const hub = hubs.find((h) => h.id === wanted.id)!;
  const page = automationPageSchema.parse(first(sp.page));
  const canWrite = wanted.role === "manager";
  const isOwner = workspace.role === "owner";
  const base = `/w/${workspace.id}/channel-automation`;
  const filters = automationFiltersSchema.parse({ q: first(sp.q), platform: first(sp.platform), status: first(sp.status), mode: first(sp.mode), health: first(sp.health), group: first(sp.group), parent: first(sp.parent) });
  // Filters survive HUB switches and pagination (only validated values are ever put back into a URL).
  const href = (hubId: string, p?: number) => {
    const u = new URLSearchParams({ hub: hubId });
    for (const [k, v] of Object.entries(filters)) if (v) u.set(k, v);
    if (p && p > 1) u.set("page", String(p));
    return `${base}?${u.toString()}`;
  };
  const filtered = Object.values(filters).some(Boolean);

  let data: Awaited<ReturnType<typeof listAutomationRows>> | null = null;
  try { data = await listAutomationRows(workspace.id, wanted.id, page, filters); } catch { data = null; }
  const groups = await listGroupOptions(workspace.id, wanted.id, first(sp.gq), filters.group === "invalid" ? undefined : filters.group);

  return (
    <div className="module-page" data-testid="channel-automation-page">
      <ModuleHeader icon={CalendarClock} title="Channel Automation" titleTestId="channel-automation-title" breadcrumbs={globalModuleCrumbs(workspace, "Channel Automation")}
        description="Cấu hình tham gia, mode, lịch, tần suất và quota theo từng kênh. Kênh, credential và nhóm được quản lý ở Channel Management."
        help={{ summary: "Cấu hình khác với mode hiệu lực", testId: "channel-automation-note",
          children: <p>Mỗi kênh có ba lớp riêng: cấu hình (chỉnh được), mode hiệu lực và chặn do cấp trên (chỉ đọc). Việc lưu không bật gửi bài và trang này không có đường gửi.</p> }} />
      {allowed.length > 1 ? (
        <nav aria-label="Lọc HUB" className="flex flex-wrap gap-2" data-testid="ca-hub-filter">
          {allowed.map((h) => <Link key={h.id} href={href(h.id)} aria-current={h.id === wanted.id ? "page" : undefined} className={segmentClass(h.id === wanted.id)}>{hubDisplayName(hubs.find((x) => x.id === h.id) ?? hub)}</Link>)}
        </nav>
      ) : null}
      <form method="get" role="search" aria-label="Tìm và lọc kênh" className="flex flex-wrap items-end gap-3 text-sm" data-testid="ca-filters">
        <input type="hidden" name="hub" value={wanted.id} />
        <label className="grid gap-1 font-medium">Tên kênh<input type="search" name="q" defaultValue={filters.q ?? ""} maxLength={60} className={`${inputClass} min-h-11`} data-testid="ca-filter-q" /></label>
        <label className="grid gap-1 font-medium">Nền tảng
          <select name="platform" defaultValue={filters.platform ?? ""} className={`${inputClass} min-h-11`}><option value="">Tất cả</option><option value="telegram">Telegram</option><option value="discord">Discord</option><option value="facebook">Facebook</option></select></label>
        <label className="grid gap-1 font-medium">Trạng thái kênh
          <select name="status" defaultValue={filters.status ?? ""} className={`${inputClass} min-h-11`}><option value="">Tất cả</option><option value="active">Đang dùng</option><option value="archived">Đã lưu trữ</option></select></label>
        <label className="grid gap-1 font-medium">Mode đã cấu hình
          <select name="mode" defaultValue={filters.mode ?? ""} className={`${inputClass} min-h-11`}><option value="">Tất cả</option><option value="off">Off</option><option value="semi">Semi</option><option value="auto">Auto</option></select></label>
        <label className="grid gap-1 font-medium">Sức khỏe đã lưu
          <select name="health" defaultValue={filters.health ?? ""} className={`${inputClass} min-h-11`}><option value="">Tất cả</option><option value="ok">Tốt</option><option value="degraded">Suy giảm</option><option value="failing">Lỗi</option><option value="unknown">Chưa kiểm tra</option></select></label>
        <label className="grid gap-1 font-medium">Tìm nhóm theo tên
          <input type="search" name="gq" maxLength={60} defaultValue={(first(sp.gq) ?? "").slice(0, 60)} className={`${inputClass} min-h-11`} data-testid="ca-filter-group-q" /></label>
        <label className="grid gap-1 font-medium">Nhóm
          <select name="group" defaultValue={filters.group ?? ""} className={`${inputClass} min-h-11`} data-testid="ca-filter-group"><option value="">Tất cả</option>
            {(groups?.options ?? []).map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}
            {filters.group && !(groups?.options ?? []).some((g) => g.id === filters.group) ? <option value={filters.group}>Nhóm đã chọn</option> : null}</select></label>
        <label className="grid gap-1 font-medium">Chặn do cấp trên
          <select name="parent" defaultValue={filters.parent ?? ""} className={`${inputClass} min-h-11`} data-testid="ca-filter-parent"><option value="">Tất cả</option><option value="blocked">Bị chặn (HUB/nhóm)</option><option value="not_blocked">Không bị chặn</option><option value="unknown">Không xác định</option></select></label>
        <button type="submit" className={`${buttonClass.secondary} min-h-11`}>Lọc</button>
        {filtered ? <Link href={`${base}?hub=${wanted.id}`} className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" data-testid="ca-filter-reset">Xóa bộ lọc</Link> : null}
        <p className="w-full text-xs text-slate-600 dark:text-slate-400">Lọc mode chỉ khớp kênh đã có cấu hình lưu. Sức khỏe là giá trị đã lưu từ Channel Management, không kiểm tra trực tiếp. Chặn do cấp trên chỉ tính Emergency Stop của HUB và nhóm (không tính stop riêng của kênh); thiếu dữ liệu stop là “Không xác định”, không bao giờ là “không bị chặn”. Bộ lọc áp dụng cho toàn bộ HUB trước khi chia trang.{groups === null ? " Không đọc được danh sách nhóm." : groups.truncated ? ` Chỉ liệt kê ${GROUP_OPTIONS_MAX} nhóm đầu; nhập tên nhóm vào ô “Tìm nhóm theo tên” rồi bấm Lọc để thu hẹp.` : ""}</p>
      </form>
      {!canWrite ? <Notice tone="info" testId="ca-readonly">Bạn chỉ có quyền xem. Cấu hình kênh do quản lý HUB thay đổi.</Notice> : null}
      {data ? (
        <div className="rounded-xl border border-slate-200 bg-white p-3 dark:border-slate-700 dark:bg-slate-900" data-testid="ca-hub-stop">
          <StopControl key={stopKey(data.hubStop)} workspaceId={workspace.id} hubId={wanted.id} kind="hub" stop={data.hubStop} canSet={canWrite && isOwner} canClear={canWrite && isOwner} label="Stop HUB" />
        </div>
      ) : null}
      {data === null ? <Notice tone="error" testId="ca-error">Không tải được danh sách kênh. Vui lòng tải lại trang.</Notice>
        : data.items.length === 0 && page === 1 && filtered ? <EmptyState title="Không có kênh khớp bộ lọc">Hãy đổi hoặc xóa bộ lọc.</EmptyState>
        : data.items.length === 0 && page === 1 ? (
          <EmptyState title="Chưa có kênh">Thêm kênh ở <Link className="text-indigo-600 hover:underline" href={`/w/${workspace.id}/hubs/${wanted.id}/channels`}>Channel Management</Link>.</EmptyState>
        ) : (
          <>
            {data.items.length === 0 ? <Notice tone="info" testId="ca-empty-page">Trang này không còn kênh nào. Hãy quay lại trang trước.</Notice> : null}
            {canWrite && data.items.length ? <BulkBar key={`${wanted.id}:${page}:${href(wanted.id)}`} workspaceId={workspace.id} hubId={wanted.id} page={page} filters={filters} isOwner={isOwner} /> : null}
            <ul className="space-y-3" aria-label="Kênh của HUB" data-testid="ca-list">
              {data.items.map((row) => <ChannelRow key={`${wanted.id}:${row.id}:${row.config?.version ?? 0}`} workspaceId={workspace.id} hubId={wanted.id} row={row} canWrite={canWrite} isOwner={isOwner} />)}
            </ul>
            <nav aria-label="Phân trang" className="flex items-center gap-3 pb-16 text-sm sm:pb-0" data-testid="ca-pagination">
              {page > 1 ? <Link className="min-h-11 inline-flex items-center text-indigo-600 hover:underline" href={href(wanted.id, page - 1)}>Trang trước</Link> : null}
              <span>Trang {page}</span>
              {data.hasMore ? <Link className="min-h-11 inline-flex items-center text-indigo-600 hover:underline" href={href(wanted.id, page + 1)}>Trang sau</Link> : null}
            </nav>
          </>
        )}
      <div className="flex flex-wrap gap-4 text-sm font-medium">
        <Link href={`/w/${workspace.id}/hubs/${wanted.id}/channels`} className="min-h-11 inline-flex items-center text-indigo-600 hover:underline" data-testid="ca-open-channel-management">Mở trong Channel Management</Link>
        <Link href={`/w/${workspace.id}/approvals?view=cp08`} className="min-h-11 inline-flex items-center text-indigo-600 hover:underline" data-testid="ca-open-approvals">Bài chờ duyệt (duyệt đúng phiên bản)</Link>
      </div>
    </div>
  );
}
