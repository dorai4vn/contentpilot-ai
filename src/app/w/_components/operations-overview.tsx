import type { LucideIcon } from "lucide-react";
import { Activity, AlertTriangle, CheckCircle2, ClipboardCheck, LayoutDashboard, Send, TriangleAlert } from "lucide-react";
import { SoccerBall } from "./soccer-ball-icon";
import Link from "next/link";
import type { ReactNode } from "react";

import { MonitorPoller } from "@/app/w/[workspaceId]/automation/monitor-poller";
import { KIND_TEXT, MODE_TEXT, STATUS_TEXT } from "@/app/w/[workspaceId]/automation/live-monitor";
import { isStale, liveStatus, sourceRows, splitRuns, stageStates, STAGES, FAILURE_LABELS, type Monitor } from "@/lib/sports-news/monitor-view";
import { buildActivity, formatDubaiStamp, epochOf } from "@/lib/sports-news/dubai-time";
import { buildActionPanel, buildKpis, dubaiTodayRow } from "@/lib/sports-news/overview-model";
import { MAX_SCAN_SOURCES } from "@/lib/sports-news/rss-sources";

import { ModuleHeader } from "./module-header";
import type { loadOverview } from "../_lib/overview";

type Data = Awaited<ReturnType<typeof loadOverview>>;

const when = (iso: string) => formatDubaiStamp(epochOf(iso)) ?? "Không rõ thời gian";

function KpiCard({ label, kpi, icon: Icon, testId }: { label: string; kpi: { value: number | null; caption: string; detail: string }; icon: LucideIcon; testId: string }) {
  return (
    <article className="cp-kpi" title={kpi.detail} data-testid={testId} data-known={kpi.value === null ? "no" : "yes"}>
      <div className="cp-kpi-head"><span>{label}</span><Icon size={16} aria-hidden="true" /></div>
      <p className="cp-kpi-value">{kpi.value === null ? <><span aria-hidden="true">—</span><span className="cp-kpi-unknown">Chưa có dữ liệu</span></> : kpi.value.toLocaleString("vi-VN")}</p>
      <p className="cp-kpi-note">{kpi.caption}<span className="sr-only"> — {kpi.detail}</span></p>
    </article>
  );
}

function MonitorPanel({ data, workspaceId }: { data: Data; workspaceId: string }) {
  const mode = data.modeRow?.mode ?? null; // null = unknown (read failed / unexpected value), never "off"
  const monitor: Monitor | null = data.monitor;
  const modeUnknown = data.fn12Configured && mode === null;
  const { status, run } = liveStatus(monitor, mode ?? "auto");
  const { scan } = splitRuns(monitor);
  const stale = Boolean(scan && monitor && isStale(scan, monitor.server_now));
  const polling = data.fn12Configured && mode !== "off";
  const live = mode !== null && mode !== "off" && status === "running";
  const badge = !data.fn12Configured ? "Chưa cấu hình"
    : modeUnknown ? `Chưa xác định chế độ${monitor ? ` · ${STATUS_TEXT[status]}` : ""}`
    : `${STATUS_TEXT[status]}${run && status === "running" ? ` · ${KIND_TEXT[run.kind]}` : ""}`;
  return (
    <section className="cp-panel" aria-labelledby="ov-monitor" data-testid="overview-monitor" data-status={!data.fn12Configured ? "unconfigured" : modeUnknown ? "mode-unknown" : status} data-polling={polling ? "yes" : "no"}>
      {polling ? <MonitorPoller /> : null}
      <div className="cp-panel-head">
        <h2 id="ov-monitor"><Activity size={16} aria-hidden="true" /> Automation Live Monitor</h2>
        <span className={`football-state ${live ? "is-on" : ""}`} role="status">{badge}</span>
      </div>
      {modeUnknown ? <p className="cp-empty" role="alert"><TriangleAlert size={16} aria-hidden="true" /> Không xác định được chế độ tự động (không đọc được hoặc giá trị không hợp lệ). Đây không phải trạng thái Off; kiểm tra ở Auto Post.</p> : null}
      {!data.fn12Configured ? <p className="cp-empty">Auto Post chưa được cấu hình cho không gian này nên chưa có dữ liệu giám sát.</p>
        : !monitor ? <p className="cp-empty" role="alert">Không đọc được dữ liệu giám sát. Bạn vẫn có thể dùng Auto Post để điều khiển.</p>
        : !scan ? <p className="cp-empty">Chưa có lượt quét RSS nào được ghi nhận. Dữ liệu chỉ xuất hiện sau lượt quét thật đầu tiên.</p>
        : <>
          <p className="cp-sub">{scan.finished_at ? "Lượt quét RSS gần nhất" : stale ? "Lượt quét RSS gần nhất (mất heartbeat — có thể đã dừng)" : "Lượt quét RSS đang chạy"} · bắt đầu <time dateTime={scan.started_at}>{when(scan.started_at)}</time></p>
          <ol className="football-monitor-stages" aria-label="Các bước pipeline">
            {STAGES.map(([key, label]) => { const state = stageStates(scan, stale)[key] ?? "pending"; return <li key={key} data-stage={key} data-state={state} aria-current={state === "active" ? "step" : undefined}>{label}<span className="sr-only"> — {state === "done" ? "đã chạy" : state === "active" ? "đang chạy" : state === "interrupted" ? "dừng tại đây" : state === "skipped" ? "không chạy / không ghi nhận" : "chưa tới"}</span></li>; })}
          </ol>
          <ul className="football-monitor-feeds" aria-label="Nguồn RSS">
            {sourceRows(scan, stale, data.sources?.effective ?? undefined, data.sources?.labels).map((row) => <li key={row.id} data-source={row.id} data-state={row.state} className={row.state === "failed" ? "is-failed" : ""}>
              <span>{row.label}</span>
              <span>{row.state === "ok" ? (row.accepted === null ? "Đọc được · chưa ghi nhận số bài" : `${row.accepted} bài hợp lệ`) : row.state === "failed" ? `Lỗi: ${FAILURE_LABELS[row.failure ?? ""] ?? "không rõ"}` : row.state === "fetching" ? "Đang tải…" : row.state === "retired" ? "Đã đổi cấu hình" : "Chưa ghi nhận"}</span>
            </li>)}
          </ul>
        </>}
      {monitor ? <p className="cp-foot">Cập nhật <time dateTime={monitor.server_now}>{when(monitor.server_now)}</time> · {polling ? "tự làm mới ~10 giây khi tab hiển thị" : "không tự làm mới (Auto Post đang tắt)"} · <Link href={`/w/${workspaceId}/automation`}>Mở Auto Post</Link></p> : null}
    </section>
  );
}

function SystemPanel({ data, workspaceId }: { data: Data; workspaceId: string }) {
  const row = data.modeRow;
  const { scan } = splitRuns(data.monitor);
  const items: [string, ReactNode][] = !data.fn12Configured
    ? [["Chế độ", "Chưa cấu hình Auto Post"], ["Quét gần nhất", "Chưa có dữ liệu"], ["Nguồn RSS", "Chưa cấu hình"]]
    : [
      ["Chế độ", row ? MODE_TEXT[row.mode] : "Không xác định"],
      ["Quét gần nhất", row?.lastScanAt ? when(row.lastScanAt) : row ? "Chưa có lượt quét" : "Chưa có dữ liệu"],
      // Configured/enabled counts come from the real source configuration (one RPC); unknown stays unknown, never a guessed number.
      ["Nguồn RSS", <Link key="src" href={`/w/${workspaceId}/news?tab=sources`}>{data.sources?.configured == null ? "Chưa đọc được cấu hình" : `${data.sources.enabled} bật / ${data.sources.configured} cấu hình (tối đa ${MAX_SCAN_SOURCES}/lượt)`}</Link>],
      ["Đọc được ở lượt quét đó", scan ? `${scan.feeds.filter((feed) => feed.state === "ok").length}/${scan.feeds.length} nguồn` : "Chưa có lượt quét ghi nhận"],
    ];
  return (
    <section className="cp-panel" aria-labelledby="ov-system" data-testid="overview-system">
      <div className="cp-panel-head"><h2 id="ov-system">Trạng thái hệ thống</h2></div>
      <dl className="cp-dl">
        {items.map(([k, v]) => <div key={k}><dt>{k}</dt><dd>{v}</dd></div>)}
      </dl>
      <p className="cp-foot">Chế độ do Auto Post điều khiển; Overview chỉ đọc. <Link href={`/w/${workspaceId}/automation`}>Thay đổi chế độ</Link></p>
    </section>
  );
}

export function OperationsOverview({ data, workspaceId }: { data: Data; workspaceId: string }) {
  const kpis = buildKpis({ collectedToday: data.collectedToday, pending: data.pending, monitor: data.monitor, analytics: data.analytics, fn12Configured: data.fn12Configured });
  const today = dubaiTodayRow(data.analytics);
  const panel = buildActionPanel({ workspaceId, pending: data.pending, failed: today?.failed ?? null, uncertain: today?.uncertain ?? null, autoApplicable: data.fn12Configured });
  const activity = buildActivity(data.news, data.events);
  const readFailed = data.fn12Configured && (!data.monitor || !data.analytics);

  return (
    <div className="cp-overview module-page" data-testid="operations-overview">
      <ModuleHeader icon={LayoutDashboard} title="Tổng quan" titleTestId="overview-title" description="Tin bóng đá, phê duyệt và tự động hóa trong một không gian làm việc." />
      <div className="cp-hero" data-testid="overview-hero">
        <p className="cp-hero-tagline">Your content. <span>Your control.</span></p>
      </div>
      {readFailed ? <p role="alert" className="football-feedback is-error">Một số số liệu Auto Post chưa đọc được và được hiển thị là “Chưa có dữ liệu”, không phải 0.</p> : null}
      <section className="cp-kpis" aria-label="Chỉ số chính">
        <KpiCard label="Tin thu thập" kpi={kpis.collected} icon={SoccerBall} testId="kpi-collected" />
        <KpiCard label="Chờ duyệt" kpi={kpis.pending} icon={ClipboardCheck} testId="kpi-pending" />
        <KpiCard label="Đã xuất bản" kpi={kpis.published} icon={Send} testId="kpi-published" />
        <KpiCard label="Lỗi xuất bản" kpi={kpis.failed} icon={AlertTriangle} testId="kpi-failed" />
      </section>
      <div className="cp-main-grid">
        <MonitorPanel data={data} workspaceId={workspaceId} />
        <SystemPanel data={data} workspaceId={workspaceId} />
      </div>
      <div className="cp-lower-grid">
        <section className="cp-panel" aria-labelledby="ov-recent" data-testid="overview-recent">
          <div className="cp-panel-head"><h2 id="ov-recent">Hoạt động gần đây</h2><Link href={`/w/${workspaceId}/news`}>Newsroom</Link></div>
          {activity === null ? <p className="cp-empty" role="alert">Không đọc được hoạt động gần đây.</p>
            : activity.length === 0 ? <p className="cp-empty">Chưa có hoạt động nào được ghi nhận.</p>
            : <ul className="cp-list" aria-label="Dòng thời gian hoạt động">{activity.map((e) => <li key={e.key} data-kind={e.kind}><span className="cp-list-title">{e.label}</span>{e.epoch === null ? <span>Không rõ thời gian</span> : <time dateTime={e.at}>{when(e.at)}</time>}</li>)}</ul>}
          {data.news === null && activity ? <p className="cp-empty" role="alert">Không đọc được danh sách tin.</p> : null}
          {data.events === null && activity ? <p className="cp-empty" role="alert">Không đọc được lịch sử đổi chế độ.</p> : null}
        </section>
        <section className="cp-panel" aria-labelledby="ov-actions" data-testid="overview-actions">
          <div className="cp-panel-head"><h2 id="ov-actions">Cần xử lý</h2></div>
          {panel.items.length ? <ul className="cp-list">{panel.items.map((a) => <li key={a.key}><Link href={a.href} className="cp-action"><TriangleAlert size={16} aria-hidden="true" /><span><strong>{a.label}</strong><small>{a.detail}</small></span></Link></li>)}</ul> : null}
          {panel.state === "clear" ? <p className="cp-empty" data-testid="actions-clear"><CheckCircle2 size={16} aria-hidden="true" /> Không có mục nào cần xử lý (mọi nguồn đã đọc được và bằng 0).</p> : null}
          {panel.unknown.length ? <p className="cp-empty" role="alert" data-testid="actions-partial"><TriangleAlert size={16} aria-hidden="true" /> {panel.state === "unknown" ? "Chưa có dữ liệu để xác định việc cần xử lý" : "Dữ liệu chưa đầy đủ — danh sách trên có thể thiếu mục"}: không đọc được {panel.unknown.map((k) => ({ pending: "yêu cầu chờ duyệt", failed: "lượt gửi lỗi", uncertain: "lượt gửi chưa rõ kết quả" })[k]).join(", ")}.</p> : null}
        </section>
      </div>
    </div>
  );
}

