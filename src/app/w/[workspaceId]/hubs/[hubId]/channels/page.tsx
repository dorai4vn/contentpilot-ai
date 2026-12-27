import { Radio } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { credentialKeyConfigured } from "@/lib/channels/crypto";
import { facebookConfig } from "@/lib/channels/facebook-connect";
import { countEnabledChannels, getFacebookAppReview, getHubRole, listChannels, listGrants, listGroups, listMemberIdentities } from "@/lib/channels/queries";
import { getHub } from "@/lib/hubs/queries";
import { pageSchema, platformSchema } from "@/lib/validation/channels";
import { uuidSchema } from "@/lib/validation/content";
import { listWorkspaceMembers } from "@/lib/workspaces/queries";

import { AutomationSummary } from "../../../channel-automation/summary";
import { ModuleHeader, hubModuleCrumbs } from "../../../../_components/module-header";
import { Card, EmptyState } from "../../../../_components/ui";
import { loadWorkspace, routeId } from "../../../../_lib/load";
import { AccessManager, ChannelManager } from "./channel-manager";

export const metadata: Metadata = { title: "Kênh của HUB" };

/** Fixed ?fb= codes from the Facebook Connect route handlers (FB2); anything else shows nothing. */
const FB_NOTICE: Record<string, string> = {
  not_configured: "Chưa cấu hình Meta App hoặc khóa mã hóa trên máy chủ.",
  forbidden: "Bạn cần quyền quản lý HUB để kết nối Facebook.",
  cancelled: "Đã hủy kết nối Facebook.",
  state_invalid: "Phiên kết nối không hợp lệ hoặc đã hết hạn. Vui lòng bấm Kết nối Facebook lại.",
  exchange_failed: "Facebook không xác nhận được quyền. Vui lòng thử lại.",
  network_error: "Không liên lạc được với Facebook. Vui lòng thử lại.",
  failed: "Không thể hoàn tất kết nối Facebook. Vui lòng thử lại.",
};
const fbNotice = (code: string | undefined) => (code && Object.hasOwn(FB_NOTICE, code) ? FB_NOTICE[code] : null);

/**
 * Channels of one HUB (CP04). Access is decided by the database: `hub_access_role` (Owner = manager; Admin only in granted HUBs; ordinary member read-only
 * only with an explicit grant). Without access the page is a 404 (no hint that the HUB or its channels exist).
 */
export default async function HubChannelsPage({ params, searchParams }: PageProps<"/w/[workspaceId]/hubs/[hubId]/channels">) {
  const { workspaceId, hubId: hubParam } = await params;
  const sp = await searchParams;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/hubs/${hubParam}/channels`);
  const hubId = routeId(hubParam);
  const role = await getHubRole(workspace.id, hubId);
  if (!role) notFound();
  const hub = await getHub(workspace.id, hubId);
  if (!hub) notFound();

  const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
  const page = pageSchema.parse(first(sp.page));
  const platform = platformSchema.safeParse(first(sp.platform));
  const groupParam = uuidSchema.safeParse(first(sp.group));
  const groupId = groupParam.success ? groupParam.data : null;
  const [{ items, hasMore }, groups, enabledCount] = await Promise.all([
    listChannels(workspace.id, hubId, { page, platform: platform.success ? platform.data : null, groupId }),
    listGroups(workspace.id, hubId),
    countEnabledChannels(workspace.id, hubId),
  ]);
  const canManage = role === "manager";

  let members: { userId: string; label: string; workspaceRole: "admin" | "member"; role: "viewer" | "manager" | null }[] = [];
  const isOwner = workspace.role === "owner";
  const facebookReview = isOwner ? await getFacebookAppReview(workspace.id) : null;
  if (isOwner) {
    const [all, grants] = await Promise.all([listWorkspaceMembers(workspace.id), listGrants(workspace.id, hubId)]);
    const identities = await listMemberIdentities(workspace.id);
    // Meaningful identity only: display name, else the email of a member of THIS workspace (Owner-scoped RPC), else a neutral label.
    const labelOf = (id: string) => {
      const i = identities.get(id);
      return i?.displayName?.trim() ? (i.email ? `${i.displayName} (${i.email})` : i.displayName) : i?.email ?? `Thành viên ${id.slice(0, 6)}`;
    };
    const granted = new Map(grants.map((g) => [g.userId, g.role]));
    members = all.flatMap((m) => (m.role === "owner" ? [] : [{ userId: m.userId, label: labelOf(m.userId), workspaceRole: m.role, role: granted.get(m.userId) ?? null }]));
  }

  return (
    <div className="module-page" data-testid="hub-channels-page">
      <ModuleHeader icon={Radio} title="Channel Management" titleTestId="channels-title"
        breadcrumbs={hubModuleCrumbs(workspace.id, hub, "Channel Management", "channels-hub-context")}
        description="Quản lý, kết nối và phân nhóm các kênh theo brand, nền tảng mạng xã hội."
        help={{ summary: "Khả năng gửi hiện tại", testId: "channels-capability-note",
          children: <p>Kênh mới ở trạng thái tắt. Owner bật gửi từng kênh; mọi kênh đang bật trong HUB (Telegram, Discord, Facebook Page) đều nhận bài như nhau, mỗi kênh dùng token riêng. Kênh lỗi token hoặc kênh đích sẽ tự tắt và hiện cảnh báo ở đây. Facebook Page chỉ bật gửi được sau khi Owner xác nhận Meta đã duyệt App Review (ở cuối trang).</p> }} />
      <p className="text-sm"><Link className="inline-flex min-h-11 items-center font-medium text-indigo-600 hover:underline" href={`/w/${workspace.id}/channel-automation?hub=${hub.id}`} data-testid="channels-open-channel-automation">Cấu hình tự động theo kênh → Channel Automation</Link></p>
      <AutomationSummary workspaceId={workspace.id} hubId={hub.id} hubName={hub.name} />
      <ChannelManager workspaceId={workspace.id} hubId={hub.id} channels={items} groups={groups} canManage={canManage}
        keyConfigured={credentialKeyConfigured()} page={page} hasMore={hasMore}
        platform={platform.success ? platform.data : null} groupId={groupId} isOwner={isOwner} enabledCount={enabledCount} facebookReview={facebookReview}
        facebookConnect={facebookConfig() !== null && credentialKeyConfigured()} facebookNotice={fbNotice(first(sp.fb))} />
      {isOwner ? (
        <Card><AccessManager workspaceId={workspace.id} hubId={hub.id} members={members} /></Card>
      ) : null}
      {items.length === 0 && page === 1 && !canManage ? <EmptyState title="Chưa có kênh">Quản lý HUB sẽ thêm kênh khi cần.</EmptyState> : null}
      <Link href={`/w/${workspace.id}/settings`} className="text-sm font-medium text-indigo-600 hover:underline">Quay lại Quản lý HUB</Link>
    </div>
  );
}
