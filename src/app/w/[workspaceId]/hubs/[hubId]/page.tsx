import { Layers } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { getHub } from "@/lib/hubs/queries";

import { Badge, Breadcrumbs, Card, Notice, PageHeader } from "../../../_components/ui";
import { loadWorkspace, routeId } from "../../../_lib/load";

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

  return (
    <div className="space-y-6" data-testid="hub-page">
      <div>
        <Breadcrumbs items={[{ label: "Cài đặt", href: `/w/${workspace.id}/settings` }, { label: hub.name }]} />
        <PageHeader icon={Layers} title={hub.name} titleTestId="hub-title" description={hub.description ?? `Mã HUB: ${hub.slug}`}
          badge={<Badge tone={archived ? "neutral" : hub.inert ? "indigo" : "emerald"}>{archived ? "Đã lưu trữ" : hub.inert ? "Chưa kích hoạt" : "Đang hoạt động"}</Badge>} />
      </div>
      {archived ? <Notice tone="warning" testId="hub-archived">HUB đã lưu trữ: dữ liệu được giữ nguyên nhưng không nhận thao tác mới.</Notice> : null}
      {!hub.inert ? (
        <Card>
          <p className="text-sm text-slate-700">Đây là HUB Football hiện hữu. Newsroom, Chờ duyệt và Auto Post vẫn hoạt động như trước.</p>
          <Link href={`/w/${workspace.id}/news`} className="mt-2 inline-block text-sm font-medium text-indigo-600 hover:underline">Mở Newsroom</Link>
        </Card>
      ) : (
        <Card>
          <dl className="grid gap-3 text-sm sm:grid-cols-2" data-testid="hub-inert-state">
            <div><dt className="text-xs text-slate-500">Chế độ tự động</dt><dd className="font-semibold text-slate-900">Off</dd></div>
            <div><dt className="text-xs text-slate-500">Kênh đang bật</dt><dd className="font-semibold text-slate-900">0</dd></div>
            <div><dt className="text-xs text-slate-500">Nguồn RSS / worker / đăng bài</dt><dd className="font-semibold text-slate-900">Chưa có</dd></div>
            <div><dt className="text-xs text-slate-500">Credential</dt><dd className="font-semibold text-slate-900">Không kế thừa</dd></div>
          </dl>
          <p className="mt-3 text-xs text-slate-500">Chưa có đích đăng đủ điều kiện. Việc thêm kênh và nhóm kênh sẽ có ở bước sau; HUB này không dùng cấu hình của HUB Football.</p>
        </Card>
      )}
      {permissions.manageProjects ? <Link href={`/w/${workspace.id}/settings`} className="text-sm font-medium text-indigo-600 hover:underline">Quản lý HUB trong Cài đặt</Link> : null}
    </div>
  );
}
