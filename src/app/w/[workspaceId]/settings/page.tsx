import { Settings } from "lucide-react";
import type { Metadata } from "next";

import { listHubs } from "@/lib/hubs/queries";
import { ROLE_LABELS } from "@/lib/workspaces/labels";

import { ModuleHeader, globalModuleCrumbs } from "../../_components/module-header";
import { Card } from "../../_components/ui";
import { loadWorkspace } from "../../_lib/load";
import { HubManagement } from "./hub-management";
import { RenameWorkspaceForm } from "./rename-workspace-form";

export const metadata: Metadata = { title: "Cài đặt không gian làm việc" };

export default async function WorkspaceSettingsPage({ params }: PageProps<"/w/[workspaceId]/settings">) {
  const { workspaceId } = await params;
  const { workspace, permissions } = await loadWorkspace(workspaceId, `/w/${workspaceId}/settings`);

  const hubs = await listHubs(workspace.id);

  return (
    <div className="module-page">
      <ModuleHeader
        icon={Settings}
        title="Cài đặt"
        breadcrumbs={globalModuleCrumbs(workspace, "Cài đặt")}
        description={`Vai trò của bạn: ${ROLE_LABELS[workspace.role]}.`}
        help={{ summary: "Về đổi tên", children: <p>Đổi tên không làm thay đổi liên kết, dữ liệu hay thành viên.</p> }}
      />
      <Card>
        <RenameWorkspaceForm
          key={workspace.name}
          workspaceId={workspace.id}
          currentName={workspace.name}
          canEdit={permissions.manageWorkspace}
        />
      </Card>
      <Card>
        <HubManagement workspaceId={workspace.id} canManage={permissions.manageProjects} hubs={hubs} />
      </Card>
    </div>
  );
}
