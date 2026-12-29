import { Radio } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { facebookChannelsByPage, getHubRole, readFacebookConnectSession } from "@/lib/channels/queries";
import { getHub } from "@/lib/hubs/queries";
import { uuidSchema } from "@/lib/validation/content";

import { ModuleHeader, hubModuleCrumbs } from "../../../../../_components/module-header";
import { Card } from "../../../../../_components/ui";
import { loadWorkspace, routeId } from "../../../../../_lib/load";
import { FacebookPicker } from "./picker";

export const metadata: Metadata = { title: "Chọn Fanpage" };

/** FB2 Page picker after "Kết nối Facebook". HUB manager only; the session is the caller's own (database-enforced). */
export default async function FacebookPickerPage({ params, searchParams }: PageProps<"/w/[workspaceId]/hubs/[hubId]/channels/facebook">) {
  const { workspaceId, hubId: hubParam } = await params;
  const sp = await searchParams;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/hubs/${hubParam}/channels`);
  const hubId = routeId(hubParam);
  if ((await getHubRole(workspace.id, hubId)) !== "manager") notFound();
  const hub = await getHub(workspace.id, hubId);
  if (!hub) notFound();
  const sid = uuidSchema.safeParse(Array.isArray(sp.session) ? sp.session[0] : sp.session);
  const [session, existing] = sid.success
    ? await Promise.all([readFacebookConnectSession(workspace.id, hubId, sid.data), facebookChannelsByPage(workspace.id, hubId)])
    : [null, null];
  const back = `/w/${workspace.id}/hubs/${hubId}/channels`;

  return (
    <div className="module-page" data-testid="facebook-picker-page">
      <ModuleHeader icon={Radio} title="Chọn Fanpage" titleTestId="facebook-picker-title"
        breadcrumbs={hubModuleCrumbs(workspace.id, hub, "Chọn Fanpage", "facebook-picker-hub-context")}
        description="Đã kết nối Facebook ✓ → chọn Page muốn thêm vào HUB." />
      <Card>
        {session && sid.success ? (
          <FacebookPicker workspaceId={workspace.id} hubId={hubId} sessionId={sid.data} pages={session.pages} existing={[...(existing?.keys() ?? [])]} />
        ) : (
          <div className="space-y-3" data-testid="facebook-picker-expired">
            <p className="text-sm text-slate-700">Phiên kết nối đã hết hạn hoặc không tồn tại.</p>
            <Link href={back} className="text-sm font-medium text-indigo-600 hover:underline">Về trang Kênh để kết nối lại</Link>
          </div>
        )}
      </Card>
    </div>
  );
}
