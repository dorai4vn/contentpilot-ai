import { AppHeader } from "@/app/_components/app-header";
import { getHubRole } from "@/lib/channels/queries";
import { listHubs } from "@/lib/hubs/queries";
import { controlCenterEntryEnabled } from "@/lib/workspaces/entry";
import { ROLE_LABELS } from "@/lib/workspaces/labels";

import { WorkspaceNav } from "../_components/workspace-nav";
import { loadWorkspace } from "../_lib/load";
import { pendingApprovalCount } from "../_lib/overview";

export default async function WorkspaceLayout({ children, params }: LayoutProps<"/w/[workspaceId]">) {
  const { workspaceId } = await params;
  const { user, workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}`);

  // Navigation badge only (read-only count under RLS); the page stays usable if it fails.
  const pendingCount = await pendingApprovalCount(workspace.id);

  // HUB list for navigation only (bounded, read-only under RLS); the shell stays usable if it fails.
  const hubs = await listHubs(workspace.id).then((all) => all.filter((h) => h.status === "active")).catch(() => []);

  // Social Channels navigation: only HUBs the database grants this user (Owner = all; Admin/Member = explicit grants; CP04.1). Navigation only; pages re-check.
  const channelHubs = workspace.role === "owner" ? hubs
    : (await Promise.all(hubs.map(async (h) => ((await getHubRole(workspace.id, h.id)) ? h : null)))).filter((h) => h !== null);

  // CP01 rollback: CONTROL_CENTER_ENTRY=off restores the previous shell (and Overview, see page.tsx) as well as the entry list.
  const controlCenter = controlCenterEntryEnabled(process.env.CONTROL_CENTER_ENTRY);

  return (
    <div className={`football-shell flex flex-1 flex-col ${controlCenter ? "cp-v2" : ""}`}>
      <AppHeader email={user.email} workspaceName={controlCenter ? workspace.name : undefined} />
      <div className="football-shell-body">
        <WorkspaceNav
          workspaceId={workspace.id}
          workspaceName={workspace.name}
          roleLabel={ROLE_LABELS[workspace.role]}
          pendingCount={pendingCount}
          automationAvailable={process.env.SPORTS_NEWS_WORKSPACE_ID === workspace.id}
          hubs={hubs.map((h) => ({ id: h.id, name: h.name, inert: h.inert }))}
          channelHubs={channelHubs.map((h) => ({ id: h.id, name: h.name, inert: h.inert }))}
          legacy={!controlCenter}
        />
        <main id="main-content" className="football-main">{children}</main>
      </div>
    </div>
  );
}
