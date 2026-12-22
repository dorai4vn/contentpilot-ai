import { ChartColumn } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { getDeliveryAnalytics } from "@/lib/analytics/queries";
import { listAuthorizedHubs } from "@/lib/channel-automation/queries";
import { hubDisplayName } from "@/lib/hubs/display";
import { listHubs } from "@/lib/hubs/queries";
import { dubaiDate } from "@/lib/sports-news/publication-day";
import { parseAnalyticsFilters } from "@/lib/validation/analytics";
import { uuidSchema } from "@/lib/validation/content";

import { ModuleHeader, globalModuleCrumbs } from "../../_components/module-header";
import { Notice, buttonClass, inputClass, segmentClass } from "../../_components/ui";
import { loadWorkspace } from "../../_lib/load";
import { AnalyticsView } from "./analytics-view";

export const metadata: Metadata = { title: "Analytics" };

const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);

/**
 * CP09 (#183): delivery analytics for ONE HUB the user may open (manager/viewer, decided by hub_access_role in the RPC too).
 * No HUB access => 404. Filters are validated server-side and retained in every link; the RPC is SELECT-only.
 */
export default async function AnalyticsPage({ params, searchParams }: PageProps<"/w/[workspaceId]/analytics">) {
  const { workspaceId } = await params;
  const sp = await searchParams;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/analytics`);
  const hubs = (await listHubs(workspace.id)).filter((h) => h.status === "active");
  const allowed = await listAuthorizedHubs(workspace.id, hubs);
  if (allowed.length === 0) notFound();
  const hubParam = first(sp.hub);
  const wanted = hubParam === undefined ? allowed[0] : allowed.find((h) => uuidSchema.safeParse(hubParam).success && h.id === hubParam);
  if (!wanted) notFound();
  const { filters, invalid } = parseAnalyticsFilters({ from: first(sp.from), to: first(sp.to), platform: first(sp.platform), channel: first(sp.channel), page: first(sp.page) }, dubaiDate(Date.now()));
  const basePath = `/w/${workspace.id}/analytics`;
  // Every link is rebuilt from validated values only.
  const href = (patch: Record<string, string | null> = {}, hubId = wanted.id) => {
    const merged: Record<string, string | null> = { hub: hubId, from: filters.from, to: filters.to, platform: filters.platform, channel: filters.channel, page: filters.page > 1 ? String(filters.page) : null, ...patch };
    if (hubId !== wanted.id) { merged.channel = null; merged.page = null; } // a channel belongs to one HUB
    const u = new URLSearchParams();
    for (const [k, val] of Object.entries(merged)) if (val) u.set(k, val);
    return `${basePath}?${u.toString()}`;
  };

  let data: Awaited<ReturnType<typeof getDeliveryAnalytics>> | null = null;
  try { data = await getDeliveryAnalytics(workspace.id, wanted.id, filters); } catch { data = null; }

  return (
    <div className="module-page" data-testid="analytics-page">
      <ModuleHeader icon={ChartColumn} title="Analytics" titleTestId="analytics-title" breadcrumbs={globalModuleCrumbs(workspace, "Analytics")}
        description="Số liệu delivery của hàng đợi gửi bài theo HUB: ảnh chụp hiện tại và khoảng ngày (giờ Dubai). Chỉ đọc."
        help={{ summary: "Cách đọc số liệu", testId: "analytics-note",
          children: <p>Mọi số là số dòng đã quan sát, không phải số đo đầy đủ. Không có dữ liệu hiển thị “—” (chưa biết), không phải 0. Trang này không gửi bài và không ghi dữ liệu.</p> }} />
      {allowed.length > 1 ? (
        <nav aria-label="Lọc HUB" className="flex flex-wrap gap-2" data-testid="an-hub-filter">
          {allowed.map((h) => <Link key={h.id} href={href({}, h.id)} aria-current={h.id === wanted.id ? "page" : undefined} className={segmentClass(h.id === wanted.id)}>{hubDisplayName(hubs.find((x) => x.id === h.id)!)}</Link>)}
        </nav>
      ) : null}
      <form method="get" role="search" aria-label="Lọc analytics" className="flex flex-wrap items-end gap-3 text-sm" data-testid="an-filters">
        <input type="hidden" name="hub" value={wanted.id} />
        {filters.channel ? <input type="hidden" name="channel" value={filters.channel} /> : null}
        <label className="grid gap-1 font-medium">Từ ngày<input type="date" name="from" defaultValue={filters.from} required className={`${inputClass} min-h-11`} data-testid="an-filter-from" /></label>
        <label className="grid gap-1 font-medium">Đến ngày<input type="date" name="to" defaultValue={filters.to} required className={`${inputClass} min-h-11`} data-testid="an-filter-to" /></label>
        <label className="grid gap-1 font-medium">Nền tảng
          <select name="platform" defaultValue={filters.platform ?? ""} className={`${inputClass} min-h-11`} data-testid="an-filter-platform"><option value="">Tất cả</option><option value="telegram">Telegram</option><option value="discord">Discord</option><option value="facebook">Facebook</option></select></label>
        <button type="submit" className={`${buttonClass.secondary} min-h-11`}>Lọc</button>
        {filters.channel ? <Link href={href({ channel: null, page: null })} className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" data-testid="an-clear-channel">Bỏ lọc kênh</Link> : null}
        <p className="w-full text-xs text-slate-600 dark:text-slate-400">Khoảng 1–31 ngày theo lịch Dubai. Bộ lọc nền tảng/kênh áp dụng cho toàn bộ số liệu.</p>
      </form>
      {invalid ? <Notice tone="warning" testId="an-invalid">Một số bộ lọc không hợp lệ (ngày, khoảng 1–31 ngày, nền tảng, kênh hoặc trang) và đã được thay bằng mặc định.</Notice> : null}
      {data === null ? <Notice tone="error" testId="an-error">Không tải được số liệu analytics. Vui lòng tải lại trang hoặc kiểm tra bộ lọc kênh.</Notice>
        : <AnalyticsView data={data} base={(patch) => href(patch)} isManager={wanted.role === "manager"} />}
    </div>
  );
}
