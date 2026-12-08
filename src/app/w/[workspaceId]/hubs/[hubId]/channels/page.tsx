import { Radio } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { credentialKeyConfigured } from "@/lib/channels/crypto";
import { getHubRole, listChannels, listGrants, listGroups, listMemberIdentities } from "@/lib/channels/queries";
import { hubDisplayName } from "@/lib/hubs/display";
import { getHub } from "@/lib/hubs/queries";
import { pageSchema, platformSchema } from "@/lib/validation/channels";
import { uuidSchema } from "@/lib/validation/content";
import { listWorkspaceMembers } from "@/lib/workspaces/queries";

import { Breadcrumbs, Card, EmptyState, PageHeader } from "../../../../_components/ui";
import { loadWorkspace, routeId } from "../../../../_lib/load";
import { AccessManager, ChannelManager } from "./channel-manager";

export const metadata: Metadata = { title: "Kênh của HUB" };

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
  const [{ items, hasMore }, groups] = await Promise.all([
    listChannels(workspace.id, hubId, { page, platform: platform.success ? platform.data : null, groupId }),
    listGroups(workspace.id, hubId),
  ]);
  const canManage = role === "manager";
  const hubLabel = hubDisplayName(hub);

  let members: { userId: string; label: string; workspaceRole: "admin" | "member"; role: "viewer" | "manager" | null }[] = [];
  const isOwner = workspace.role === "owner";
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
    <div className="space-y-6" data-testid="hub-channels-page">
      <div>
        <Breadcrumbs items={[{ label: hubLabel, href: `/w/${workspace.id}/hubs/${hub.id}` }, { label: "Quản lý kênh" }]} />
        <PageHeader icon={Radio} title="Kênh của HUB" titleTestId="channels-title"
          description="Quản lý các kênh social kết nối với HUB để phân phối nội dung thủ công hoặc tự động." />
        <p className="mt-1 text-sm text-slate-600 dark:text-slate-300" data-testid="channels-hub-context">HUB: {hubLabel}</p>
        <p className="mt-1 text-sm text-slate-600 dark:text-slate-300" data-testid="channels-capability-note">Kênh mới ở trạng thái tắt. Hiện tại chỉ hỗ trợ gửi tự động qua Telegram; Discord và Facebook Page chưa gửi trực tiếp.</p>
      </div>
      <ChannelManager workspaceId={workspace.id} hubId={hub.id} channels={items} groups={groups} canManage={canManage}
        keyConfigured={credentialKeyConfigured()} page={page} hasMore={hasMore}
        platform={platform.success ? platform.data : null} groupId={groupId} />
      {isOwner ? (
        <Card><AccessManager workspaceId={workspace.id} hubId={hub.id} members={members} /></Card>
      ) : null}
      {items.length === 0 && page === 1 && !canManage ? <EmptyState title="Chưa có kênh">Quản lý HUB sẽ thêm kênh khi cần.</EmptyState> : null}
      <Link href={`/w/${workspace.id}/settings`} className="text-sm font-medium text-indigo-600 hover:underline">Quay lại Quản lý HUB</Link>
    </div>
  );
}
