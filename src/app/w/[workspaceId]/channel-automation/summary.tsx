import Link from "next/link";

import { hubAutomationSummary } from "@/lib/channel-automation/approvals";
import { getHubRole } from "@/lib/channels/queries";

const n = (v: number | null) => (v === null ? "—" : String(v));

/** Read-only CP08 summary for one HUB (real counts under the viewer's RLS; "—" = unreadable). No CRUD, no decision controls — it only links to the owning screens. */
export async function AutomationSummary({ workspaceId, hubId, hubName }: { workspaceId: string; hubId: string; hubName?: string }) {
  let s: Awaited<ReturnType<typeof hubAutomationSummary>> | null = null;
  try { s = await hubAutomationSummary(workspaceId, hubId, (await getHubRole(workspaceId, hubId)) === "manager"); } catch { s = null; }
  const stop = s === null || s.hubStopped === null ? "Không xác định" : s.hubStopped ? "Đang dừng" : "Không dừng";
  return (
    <section aria-label="Tóm tắt Channel Automation" className="rounded-xl border border-slate-200 bg-white p-3 text-sm dark:border-slate-700 dark:bg-slate-900" data-testid="ca-summary">
      <p className="font-medium text-slate-900 dark:text-slate-100">Channel Automation{hubName ? ` · HUB ${hubName}` : ""} <span className="font-normal text-slate-500 dark:text-slate-400">(chỉ HUB này, không phải cả dự án)</span></p>
      <p className="mt-1 text-slate-600 dark:text-slate-400">
        Stop HUB: {stop} · Kênh cấu hình Semi: {n(s?.semi ?? null)} · Auto: {n(s?.auto ?? null)} · Bài Semi chờ duyệt: {n(s?.pendingApprovals ?? null)}
      </p>
      <p className="mt-1 flex flex-wrap gap-4 font-medium">
        <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" href={`/w/${workspaceId}/channel-automation?hub=${hubId}`}>Mở Channel Automation</Link>
        <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" href={`/w/${workspaceId}/approvals?view=cp08`}>Bài Semi chờ duyệt</Link>
      </p>
    </section>
  );
}
