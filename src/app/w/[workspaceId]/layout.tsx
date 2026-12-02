import { AppHeader } from "@/app/_components/app-header";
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
          legacy={!controlCenter}
        />
        <main id="main-content" className="football-main">{children}</main>
      </div>
    </div>
  );
}
