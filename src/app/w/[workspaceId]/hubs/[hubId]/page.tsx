import { Layers } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { getHubRole } from "@/lib/channels/queries";
import { getHub } from "@/lib/hubs/queries";

import { Badge, Breadcrumbs, Card, Notice, PageHeader } from "../../../_components/ui";
import { loadWorkspace, routeId } from "../../../_lib/load";
import { FOOTBALL_HUB_DESCRIPTION, FOOTBALL_HUB_TITLE } from "../../settings/hub-management";

export const metadata: Metadata = { title: "HUB" };

/**
 * HUB detail (CP03). Server-side selection: the HUB is read as the user by (workspace_id, id), so an id of another
 * workspace, a hidden archived HUB (members) or a malformed id is a 404. Only honest, derived states are shown: an inert
 * HUB has no automation row, channel, RSS source or worker, so nothing here is a fabricated metric.
 */
export default async function HubPage({ params }: PageProps<"/w/[workspaceId]/hubs/[hubId]">) {
  const { workspaceId, hubId: hubParam } = await params;
  const { workspace, permissions } = await loadWorkspace(workspaceId, `/w/${workspaceId}/hubs/${hubParam}`);
  const hub = await getHub(workspace.id, routeId(hubParam));
  if (!hub) notFound();
  const archived = hub.status === "archived";
  // Channel management is offered only to who the database says has a grant on THIS HUB (Owner, or an Admin/Member with an explicit grant; CP04.1).
  const role = archived ? null : await getHubRole(workspace.id, hub.id);
  const title = hub.inert ? hub.name : FOOTBALL_HUB_TITLE;
  const description = hub.inert ? hub.description ?? "Mô tả chủ đề và định hướng nội dung của HUB." : FOOTBALL_HUB_DESCRIPTION;

  return (
    <div className="space-y-6" data-testid="hub-page">
      <div>
        <Breadcrumbs items={[{ label: "Cài đặt", href: `/w/${workspace.id}/settings` }, { label: title }]} />
        <PageHeader icon={Layers} title={title} titleTestId="hub-title" description={description}
          badge={<Badge tone={archived ? "neutral" : "emerald"}>{archived ? "Đã lưu trữ" : "HUB đang hoạt động"}</Badge>} />
      </div>
      {archived ? <Notice tone="warning" testId="hub-archived">HUB đã lưu trữ: dữ liệu được giữ nguyên nhưng không nhận thao tác mới.</Notice> : null}
      {!hub.inert ? (
        <Card>
          <p className="text-sm text-slate-700">Tin tức, duyệt bài và Auto Post của Football vẫn hoạt động như trước.</p>
          <Link href={`/w/${workspace.id}/news`} className="mt-2 inline-block text-sm font-medium text-indigo-600 hover:underline">Mở Newsroom</Link>
        </Card>
      ) : (
        <Card>
          <dl className="grid gap-3 text-sm sm:grid-cols-2" data-testid="hub-inert-state">
            <div><dt className="text-xs text-slate-500">Trạng thái HUB</dt><dd className="font-semibold text-slate-900">Đang hoạt động</dd></div>
            <div><dt className="text-xs text-slate-500">Auto Post</dt><dd className="font-semibold text-slate-900">Chưa bật</dd></div>
          </dl>
          <p className="mt-3 text-xs text-slate-500">HUB mới chưa được cấu hình kênh và đăng bài tự động.</p>
        </Card>
      )}
      {role ? <Link href={`/w/${workspace.id}/hubs/${hub.id}/channels`} data-testid="hub-channels-link" className="block text-sm font-medium text-indigo-600 hover:underline">Quản lý kênh của HUB</Link> : null}
      {permissions.manageProjects ? <Link href={`/w/${workspace.id}/settings`} className="text-sm font-medium text-indigo-600 hover:underline">Quản lý HUB trong Cài đặt</Link> : null}
    </div>
  );
}
