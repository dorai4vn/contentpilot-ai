import { CalendarClock } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { stopKey } from "@/lib/channel-automation/layers";
import { listAuthorizedHubs, listAutomationRows } from "@/lib/channel-automation/queries";
import { hubDisplayName } from "@/lib/hubs/display";
import { listHubs } from "@/lib/hubs/queries";
import { automationPageSchema } from "@/lib/validation/channel-automation";
import { uuidSchema } from "@/lib/validation/content";

import { ModuleHeader, globalModuleCrumbs } from "../../_components/module-header";
import { EmptyState, Notice, segmentClass } from "../../_components/ui";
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

  let data: Awaited<ReturnType<typeof listAutomationRows>> | null = null;
  try { data = await listAutomationRows(workspace.id, wanted.id, page); } catch { data = null; }

  return (
    <div className="module-page" data-testid="channel-automation-page">
      <ModuleHeader icon={CalendarClock} title="Channel Automation" titleTestId="channel-automation-title" breadcrumbs={globalModuleCrumbs(workspace, "Channel Automation")}
        description="Cấu hình tham gia, mode, lịch, tần suất và quota theo từng kênh. Kênh, credential và nhóm được quản lý ở Channel Management."
        help={{ summary: "Cấu hình khác với mode hiệu lực", testId: "channel-automation-note",
          children: <p>Mỗi kênh có ba lớp riêng: cấu hình (chỉnh được), mode hiệu lực và chặn do cấp trên (chỉ đọc). Việc lưu không bật gửi bài và trang này không có đường gửi.</p> }} />
      {allowed.length > 1 ? (
        <nav aria-label="Lọc HUB" className="flex flex-wrap gap-2" data-testid="ca-hub-filter">
          {allowed.map((h) => <Link key={h.id} href={`${base}?hub=${h.id}`} aria-current={h.id === wanted.id ? "page" : undefined} className={segmentClass(h.id === wanted.id)}>{hubDisplayName(hubs.find((x) => x.id === h.id) ?? hub)}</Link>)}
        </nav>
      ) : null}
      {!canWrite ? <Notice tone="info" testId="ca-readonly">Bạn chỉ có quyền xem. Cấu hình kênh do quản lý HUB thay đổi.</Notice> : null}
      {data ? (
        <div className="rounded-xl border border-slate-200 bg-white p-3 dark:border-slate-700 dark:bg-slate-900" data-testid="ca-hub-stop">
          <StopControl key={stopKey(data.hubStop)} workspaceId={workspace.id} hubId={wanted.id} kind="hub" stop={data.hubStop} canSet={canWrite && isOwner} canClear={canWrite && isOwner} label="Stop HUB" />
        </div>
      ) : null}
      {data === null ? <Notice tone="error" testId="ca-error">Không tải được danh sách kênh. Vui lòng tải lại trang.</Notice>
        : data.items.length === 0 && page === 1 ? (
          <EmptyState title="Chưa có kênh">Thêm kênh ở <Link className="text-indigo-600 hover:underline" href={`/w/${workspace.id}/hubs/${wanted.id}/channels`}>Channel Management</Link>.</EmptyState>
        ) : (
          <>
            {data.items.length === 0 ? <Notice tone="info" testId="ca-empty-page">Trang này không còn kênh nào. Hãy quay lại trang trước.</Notice> : null}
            {canWrite && data.items.length ? <BulkBar key={`${wanted.id}:${page}`} workspaceId={workspace.id} hubId={wanted.id} page={page} /> : null}
            <ul className="space-y-3" aria-label="Kênh của HUB" data-testid="ca-list">
              {data.items.map((row) => <ChannelRow key={`${wanted.id}:${row.id}:${row.config?.version ?? 0}`} workspaceId={workspace.id} hubId={wanted.id} row={row} canWrite={canWrite} isOwner={isOwner} />)}
            </ul>
            <nav aria-label="Phân trang" className="flex items-center gap-3 text-sm" data-testid="ca-pagination">
              {page > 1 ? <Link className="min-h-11 inline-flex items-center text-indigo-600 hover:underline" href={`${base}?hub=${wanted.id}&page=${page - 1}`}>Trang trước</Link> : null}
              <span>Trang {page}</span>
              {data.hasMore ? <Link className="min-h-11 inline-flex items-center text-indigo-600 hover:underline" href={`${base}?hub=${wanted.id}&page=${page + 1}`}>Trang sau</Link> : null}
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
