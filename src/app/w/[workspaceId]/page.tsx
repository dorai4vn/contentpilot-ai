import type { Metadata } from "next";

import { OperationsOverview } from "../_components/operations-overview";
import { loadWorkspace } from "../_lib/load";
import { loadOverview } from "../_lib/overview";

export const metadata: Metadata = { title: "Overview" };

export default async function WorkspaceOverview({ params }: PageProps<"/w/[workspaceId]">) {
  const { workspaceId } = await params;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}`);
  const data = await loadOverview(workspace.id);
  return <OperationsOverview data={data} workspaceId={workspace.id} />;
}
