import { Activity } from "lucide-react";

import type { SourceSummary } from "@/lib/sports-news/rss-sources";
import { COUNTER_LABELS, EVENT_LABELS, FAILURE_LABELS, REASON_LABELS, STAGES, isStale, liveStatus, nextEligibleScan, sourceRows, splitRuns, stageStates, type Monitor, type MonitorRun } from "@/lib/sports-news/monitor-view";

import { MonitorPoller } from "./monitor-poller";

export const STATUS_TEXT = {
  "no-data": "Chưa có dữ liệu chạy", error: "Không đọc được dữ liệu giám sát", off: "Đã tắt", running: "Đang chạy", stale: "Mất heartbeat (có thể đã dừng)", idle: "Rảnh",
  completed: "Hoàn tất", partial: "Hoàn tất một phần", failed: "Thất bại", stopped: "Đã dừng",
} as const;
export const KIND_TEXT = { scan: "Lượt quét RSS", tick_delivery: "Tick chỉ giao bài đã duyệt", delivery_only: "Giao bài đã duyệt" } as const;
export const MODE_TEXT = { off: "Off", semi: "Semi Publish", auto: "Auto Publish" } as const;

/** Same calendar as the quota/schedule rules and the rest of the app: Asia/Dubai. */
export const MONITOR_TIME_ZONE = "Asia/Dubai";
const when = (value: string) => new Date(value).toLocaleString("vi-VN", { timeZone: MONITOR_TIME_ZONE, dateStyle: "short", timeStyle: "medium" });
const SOURCE_TEXT = { fetching: "Đang tải…", "not-recorded": "Chưa ghi nhận", retired: "Đã đổi cấu hình" } as const;
const duration = (ms: number) => ms < 1000 ? `${ms}ms` : `${(ms / 1000).toFixed(1)}s`;

function Counters({ run }: { run: MonitorRun }) {
  const shown = COUNTER_LABELS.filter(([key]) => typeof run.counters[key] === "number");
  if (!shown.length) return <p className="mt-2 text-sm text-slate-600">Chưa có số liệu nào được ghi nhận cho lượt này.</p>;
  return <dl className="football-monitor-counters">{shown.map(([key, label]) => <div key={key}><dt>{label}</dt><dd>{run.counters[key]}</dd></div>)}</dl>;
}

function Sources({ run, stale = false, sources }: { run: MonitorRun; stale?: boolean; sources?: SourceSummary }) {
  return <ul className="football-monitor-feeds" aria-label="Nguồn RSS">{sourceRows(run, stale, sources?.effective ?? undefined, sources?.labels).map((row) => <li key={row.id} data-source={row.id} data-state={row.state} className={row.state === "failed" ? "is-failed" : ""}>
    <span>{row.label}</span>
    <span>{row.state === "ok" ? `${row.accepted ?? 0} bài hợp lệ` : row.state === "failed" ? `Lỗi: ${FAILURE_LABELS[row.failure ?? ""] ?? "không rõ nguyên nhân"}` : SOURCE_TEXT[row.state]}{row.durationMs !== null ? ` · ${duration(row.durationMs)}` : ""}</span></li>)}</ul>;
}

function Stages({ run, stale = false }: { run: MonitorRun; stale?: boolean }) {
  const states = stageStates(run, stale);
  const text = { done: "đã chạy", active: "đang chạy", pending: "chưa tới", skipped: "không chạy / không ghi nhận", interrupted: "dừng tại đây" } as const;
  return <ol className="football-monitor-stages" aria-label="Pipeline">{STAGES.map(([key, label]) => {
    const state = states[key] ?? "pending";
    return <li key={key} data-stage={key} data-state={state} aria-current={state === "active" ? "step" : undefined}>{label}<span className="sr-only"> — {text[state]}</span></li>;
  })}</ol>;
}

function RunDetail({ run, stale, sources }: { run: MonitorRun; stale: boolean; sources?: SourceSummary }) {
  return <div className="football-monitor-detail">
    <Counters run={run} />
    {run.kind === "scan" ? <>
      <h5>Nguồn RSS</h5>
      <Sources run={run} stale={stale} sources={sources} />
    </> : null}
    <h5>Dòng thời gian</h5>
    {run.events.length ? <ol className="football-mode-log">{run.events.map((event, index) => <li key={`${event.at}-${index}`}>
      <time dateTime={event.at}>{when(event.at)}</time><span>{EVENT_LABELS[event.code] ?? event.code}</span></li>)}</ol>
      : <p className="text-sm text-slate-600">Không có sự kiện đặc biệt.</p>}
  </div>;
}

const MODE_STATE = { auto: "Đang tự đăng", semi: "Chờ duyệt trước khi gửi", off: "Đã tắt" } as const;

export function LiveMonitor({ sources, monitor, mode, lastScanAt, intervalHours, dailyQuota, postsPerScan, activeSince, tagline }: {
  sources?: SourceSummary; monitor: Monitor | null; mode: "off" | "semi" | "auto"; lastScanAt: string | null; intervalHours: number; dailyQuota: number;
  postsPerScan: number; activeSince?: string | null; tagline?: string;
}) {
  const { status, run: latest } = liveStatus(monitor, mode);
  const { scan, delivery } = splitRuns(monitor);
  const next = nextEligibleScan(mode, lastScanAt, intervalHours, { scanStatus: monitor?.scan_status, scanRetries: monitor?.scan_retries, now: monitor?.server_now });
  const tickRunning = delivery && !delivery.finished_at && monitor && !isStale(delivery, monitor.server_now);
  const scanStale = Boolean(scan && monitor && isStale(scan, monitor.server_now));
  // Off but a run is still unfinished and heartbeating: the stop has not reached a safe checkpoint yet (truthful, not "Đã tắt").
  const stopping = mode === "off" && Boolean(latest && !latest.finished_at && monitor && !isStale(latest, monitor.server_now));
  const mismatch = Boolean(scan && scan.configured_mode !== mode);
  return <section className="football-panel p-6" aria-label="Trạng thái vận hành" data-testid="live-monitor" data-status={stopping ? "stopping" : status} data-mismatch={mismatch ? "yes" : "no"}>
    {mode !== "off" || status === "running" || stopping ? <MonitorPoller /> : null}
    <div className="flex flex-wrap items-center justify-between gap-3">
      <div><h3 className="football-feature-title"><Activity size={18} strokeWidth={2} aria-hidden="true" />Trạng thái vận hành</h3>{tagline ? <p className="mt-1 text-xs text-slate-500">{tagline}</p> : null}</div>
      <span className={`football-state football-monitor-${stopping ? "running" : status}`} role="status">{stopping ? "Đang dừng — lượt cũ chưa tới điểm kiểm tra" : STATUS_TEXT[status]}{latest && status === "running" ? ` · ${KIND_TEXT[latest.kind]}` : ""}</span>
    </div>
    <p className="mt-2 text-xs text-slate-500">{monitor ? <>Cập nhật lúc <time dateTime={monitor.server_now}>{when(monitor.server_now)}</time> (giờ Dubai) · tự làm mới ~10 giây khi tab đang hiển thị</> : "Không đọc được dữ liệu giám sát. Các điều khiển bên dưới vẫn hoạt động bình thường."}</p>
    <div className="football-monitor-grid">
      <div><span>Chế độ cấu hình</span><strong>{MODE_TEXT[mode]}</strong><small>{MODE_STATE[mode]}{mode === "auto" && activeSince ? <> · liên tục từ <time dateTime={activeSince}>{when(activeSince)}</time>, đến khi đổi chế độ</> : null}</small>
        <small>Tối đa {postsPerScan} bài mỗi lượt quét (mỗi {intervalHours} giờ, gộp mọi nguồn RSS) · tối đa {dailyQuota} bài mỗi ngày (giới hạn cứng, không phải mục tiêu)</small>
        <small>{scan ? `Lượt quét gần nhất chạy khi: ${MODE_TEXT[scan.configured_mode]}` : "Chưa có lượt quét"}</small>
        {mismatch ? <small className="football-monitor-mismatch" role="note">Khác cấu hình hiện tại — lượt gần nhất chạy theo chế độ cũ.</small> : null}</div>
      <div><span>Đăng thành công hôm nay (Dubai)</span><strong>{monitor ? `${monitor.confirmed_today} / ${dailyQuota}` : "—"}</strong><small>{monitor ? `Hạn mức tính ${monitor.attempts_today} lượt gửi (gồm lỗi/đang gửi)` : "Không rõ"}</small></div>
      <div><span>Lượt quét kế tiếp (sớm nhất)</span><strong>{next.kind === "at" && next.at ? <time dateTime={next.at}>{when(next.at)}</time> : next.kind === "next-tick" ? "Ở tick kế tiếp" : "Không áp dụng"}</strong><small>{next.kind === "unknown" ? "Auto Post đang Off" : `${next.retry ? "Thử lại lượt lỗi · " : ""}Theo cổng scheduler hiện có, không phải đồng hồ đếm ngược`}</small></div>
      <div><span>Giao bài đã duyệt gần nhất</span><strong>{delivery ? (tickRunning ? "Đang chạy" : delivery.outcome ? STATUS_TEXT[delivery.outcome] : "Chưa kết thúc") : "—"}</strong><small>{delivery ? <><time dateTime={delivery.started_at}>{when(delivery.started_at)}</time> · {KIND_TEXT[delivery.kind]}</> : "Không có dữ liệu"}</small></div>
    </div>
    {scan ? <div className="mt-5" data-testid="current-scan">
      <h4 className="text-sm font-bold">{scan.finished_at ? "Lượt quét RSS gần nhất" : scanStale ? "Lượt quét RSS gần nhất (mất heartbeat)" : "Lượt quét RSS đang chạy"}</h4>
      <p className="mt-1 text-xs text-slate-500">Bắt đầu <time dateTime={scan.started_at}>{when(scan.started_at)}</time>{scan.is_retry ? " · thử lại" : ""}{scan.finished_at ? <> · kết thúc <time dateTime={scan.finished_at}>{when(scan.finished_at)}</time> · {STATUS_TEXT[scan.outcome ?? "idle"]}</> : scanStale ? " · không còn heartbeat, có thể đã dừng" : " · chưa kết thúc"}</p>
      <Stages run={scan} stale={scanStale} />
      <Counters run={scan} />
      {scan.reason ? <p className="mt-2 text-sm text-slate-600">Lý do: {REASON_LABELS[scan.reason] ?? scan.reason}</p> : null}
      <h5 className="mt-4 text-xs font-bold">Nguồn RSS</h5>
      <Sources run={scan} stale={scanStale} sources={sources} />
    </div> : <p className="mt-4 text-sm text-slate-600">{monitor ? "Chưa có lượt quét RSS nào được ghi nhận. Dữ liệu chỉ xuất hiện sau lượt quét thật đầu tiên." : "Không có dữ liệu lượt quét."}</p>}
    {monitor?.runs.length ? <div className="mt-5"><h4 className="text-sm font-bold">Lịch sử lượt chạy</h4>
      <div className="football-monitor-runs">{monitor.runs.map((item) => <details key={item.id}>
        <summary><time dateTime={item.started_at}>{when(item.started_at)}</time><span>{KIND_TEXT[item.kind]}</span><span>{item.finished_at ? STATUS_TEXT[item.outcome ?? "idle"] : monitor && isStale(item, monitor.server_now) ? STATUS_TEXT.stale : "Đang chạy"}</span></summary>
        <RunDetail run={item} stale={Boolean(monitor && isStale(item, monitor.server_now))} sources={sources} /></details>)}</div></div> : null}
  </section>;
}
