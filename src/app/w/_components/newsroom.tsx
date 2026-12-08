import { ArrowUpRight, ChevronLeft, ChevronRight, Search } from "lucide-react";
import Link from "next/link";

import { DEDUP_REASON_LABELS, decisionLabel } from "@/lib/sports-news/newsroom-model";
import {
  NEWSROOM_DAY_OPTIONS, NEWSROOM_DEFAULT_DAYS, NEWSROOM_MAX_RANGE_DAYS, NEWSROOM_SOURCES, NEWSROOM_STATUSES, type NewsroomSource, STATUS_LABELS, newsroomHref, type NewsroomQuery,
} from "@/lib/sports-news/newsroom-query";
import { formatDubaiStamp } from "@/lib/sports-news/dubai-time";
import type { NewsroomPage, NewsroomRow } from "../_lib/football-news";

const stamp = (iso: string) => {
  const t = Date.parse(iso);
  return Number.isFinite(t) ? formatDubaiStamp(t) : "—";
};

const dayLabel = (day: string) => day.split("-").reverse().slice(0, 2).join("/");
/** The visible window, spelled out so nobody mistakes it for the whole archive. */
export function newsroomScope(query: NewsroomQuery): string {
  return query.days !== null
    ? `${query.days} ngày gần nhất (từ ${dayLabel(query.from)}, giờ Dubai)`
    : `${dayLabel(query.from)} → ${dayLabel(query.to ?? query.from)} (giờ Dubai)`;
}

/** GET form: filters live in the URL, work without JS, and every submit drops the cursor (back to the newest page). */
export function NewsroomFilters({ query, action, sources = NEWSROOM_SOURCES }: { query: NewsroomQuery; action: string; sources?: readonly NewsroomSource[] }) {
  const active = query.q || query.source || query.days !== NEWSROOM_DEFAULT_DAYS || query.status;
  return (
    <form method="get" action={action} className="cp-filters" role="search" aria-label="Lọc tin">
      <label className="cp-field cp-field-wide"><span>Tìm kiếm</span>
        <span className="cp-search"><Search size={14} aria-hidden="true" /><input type="search" name="q" defaultValue={query.q ?? ""} maxLength={80} placeholder="Tiêu đề hoặc liên kết" /></span></label>
      <label className="cp-field"><span>Nguồn</span>
        <select name="source" defaultValue={query.source ?? ""}><option value="">Tất cả</option>{sources.map((s) => <option key={s.host} value={s.host}>{s.name} ({s.host})</option>)}</select></label>
      <label className="cp-field"><span>Phạm vi</span>
        <select name="days" defaultValue={String(query.days ?? NEWSROOM_DEFAULT_DAYS)}>{NEWSROOM_DAY_OPTIONS.map((d) => <option key={d} value={d}>{d} ngày gần nhất</option>)}</select></label>
      <label className="cp-field"><span>Hoặc từ ngày (Dubai)</span><input type="date" name="from" defaultValue={query.days === null ? query.from : ""} /></label>
      <label className="cp-field"><span>Đến ngày (tối đa {NEWSROOM_MAX_RANGE_DAYS} ngày)</span><input type="date" name="to" defaultValue={query.days === null ? query.to ?? "" : ""} /></label>
      <label className="cp-field"><span>Xuất bản</span>
        <select name="status" defaultValue={query.status ?? ""}><option value="">Tất cả</option>{NEWSROOM_STATUSES.map((s) => <option key={s} value={s}>{STATUS_LABELS[s]}</option>)}</select></label>
      <div className="cp-filter-actions">
        <button type="submit" className="football-action">Lọc</button>
        {active ? <Link href={action} className="cp-clear">Xoá lọc</Link> : null}
      </div>
    </form>
  );
}

export function NewsroomList({ page, workspaceId }: { page: NewsroomPage; workspaceId: string }) {
  if (!page.rows.length) {
    return <div className="football-empty">{page.atFirstPage ? "Không có tin nào khớp bộ lọc trong phạm vi đang xem." : "Không còn tin ở trang này."}</div>;
  }
  // Text-only dense table: no image of any kind is requested by the list. The time shown is when the pipeline collected
  // the item (created_at), not the source's publication time (that, when known, is inside the evidence panel).
  return (
    <table className="cp-table" aria-label="Danh sách tin">
      <thead>
        <tr>
          <th scope="col" className="cp-col-time">Thu thập lúc (giờ Dubai, UTC+4)</th>
          <th scope="col" className="cp-col-title">Tiêu đề</th>
          <th scope="col" className="cp-col-source">Nguồn</th>
          <th scope="col" className="cp-col-score">Điểm</th>
          <th scope="col" className="cp-col-status">Xuất bản</th>
          <th scope="col" className="cp-col-actions">Thao tác</th>
        </tr>
      </thead>
      <tbody>
        {page.rows.map((row) => (
          <tr key={row.source_url} className="cp-trow">
            <td className="cp-col-time"><time dateTime={row.created_at}>{stamp(row.created_at)}</time></td>
            <td className="cp-col-title">
              <h2>{row.post_id ? <Link href={`/w/${workspaceId}/posts/${row.post_id}`}>{row.title}</Link> : row.title}</h2>
            </td>
            <td className="cp-col-source">{row.host}</td>
            <td className="cp-col-score"><span className="football-score" aria-label={`Điểm ${row.score} trên 10`}><strong>{row.score}</strong><span>/10</span></span></td>
            <td className="cp-col-status">
              <span className="cp-badges" aria-label="Trạng thái xuất bản">
                {row.post_id === null ? <span className="cp-badge">Chưa tạo bản nháp</span>
                  : row.publication.length ? row.publication.map((b) => <span key={b.key} className={`cp-badge cp-badge-${b.key}`}>{b.label}</span>)
                    : row.publicationComplete ? <span className="cp-badge">Chưa có yêu cầu xuất bản</span> : null}
                {row.post_id !== null && !row.publicationComplete ? <span className="cp-badge cp-badge-warn" title="Trang này có quá nhiều bản ghi xuất bản; trạng thái hiển thị có thể thiếu.">Trạng thái chưa đầy đủ</span> : null}
              </span>
            </td>
            <td className="cp-col-actions">
              <span className="cp-row-actions">
                {row.post_id ? <Link href={`/w/${workspaceId}/posts/${row.post_id}`} aria-label={`Chi tiết: ${row.title}`}>Chi tiết</Link> : null}
                <a href={row.source_url} target="_blank" rel="noopener noreferrer" className="football-source-link" aria-label={`Bài gốc (mở tab mới): ${row.title}`}>Bài gốc <ArrowUpRight size={12} aria-hidden="true" /></a>
              </span>
              <details className="cp-evidence">
                <summary aria-label={`Review Score: ${row.title}`}>Review Score{row.dedupTotal ? ` (${row.dedupTotal})` : ""}{row.dedupComplete ? "" : " — chưa đầy đủ"}</summary>
                <Evidence row={row} />
              </details>
            </td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}

function Evidence({ row }: { row: NewsroomPage["rows"][number] }) {
  const ev = row.evidence;
  return (
    <div className="cp-evidence-body">
      {ev ? (
        <>
          <p><strong>Điểm {row.score}/10</strong>{decisionLabel(ev.decision) ? ` · ${decisionLabel(ev.decision)}` : ""}{ev.threshold !== null ? ` · ngưỡng ${ev.threshold}` : ""}{ev.rubricVersion ? ` · ${ev.rubricVersion}` : ""}</p>
          {ev.components.length || ev.freshness !== null ? (
            <dl className="cp-components">
              {ev.components.map((c) => <div key={c.label}><dt>{c.label}</dt><dd>{c.value}</dd></div>)}
              {ev.freshness !== null ? <div><dt>Độ mới</dt><dd>{ev.freshness}</dd></div> : null}
            </dl>
          ) : null}
          {ev.reason ? <p>{ev.reason}</p> : null}
          {ev.publishedAt ? <p className="football-news-meta">Nguồn đăng: {stamp(ev.publishedAt)}</p> : null}
        </>
      ) : <p>Chưa có dữ liệu chấm điểm cho tin này.</p>}
      <h3>Lịch sử trùng sự kiện</h3>
      {row.dedup.length ? (
        <ul>{row.dedup.map((d) => (
          <li key={`${d.source_url}-${d.decision}-${d.role}`}>
            <strong>{d.role === "skipped_duplicate" ? (d.decision === "follow_up" ? "Tin nối tiếp" : "Tin trùng đã bỏ qua") : (d.decision === "follow_up" ? "Tin này là tin nối tiếp" : "Tin này bị đánh dấu trùng")}</strong>{" "}
            <span className="football-news-meta">{stamp(d.created_at)} · {d.reasons.map((r) => DEDUP_REASON_LABELS[r.code] ?? r.code).join(" · ") || "không có lý do"}</span>
            {d.role === "skipped_duplicate" ? <> · <a href={d.source_url} target="_blank" rel="noopener noreferrer">{(() => { try { return new URL(d.source_url).hostname; } catch { return "nguồn"; } })()}</a></> : null}
          </li>
        ))}</ul>
      ) : row.dedupComplete ? <p>Không có bản ghi trùng/nối tiếp cho tin này.</p> : <p>Chưa tải được đầy đủ lịch sử trùng của trang này.</p>}
      {row.dedupTotal > row.dedup.length ? <p className="football-news-meta">Hiển thị {row.dedup.length}/{row.dedupTotal} bản ghi mới nhất.</p> : null}
      {row.dedup.length && !row.dedupComplete ? <p className="football-news-meta">Danh sách có thể thiếu bản ghi (giới hạn truy vấn).</p> : null}
    </div>
  );
}

export function NewsroomPager({ page, query, base }: { page: NewsroomPage; query: NewsroomQuery; base: string }) {
  const first = page.rows[0], last = page.rows[page.rows.length - 1];
  const cursor = (row: NewsroomRow, dir: "older" | "newer") => ({ dir, createdAt: row.created_at, projectId: row.project_id, sourceUrl: row.source_url });
  const newer = page.hasNewer ? (first ? newsroomHref(base, query, { cursor: cursor(first, "newer") }) : newsroomHref(base, query)) : null;
  const older = page.hasOlder && last ? newsroomHref(base, query, { cursor: cursor(last, "older") }) : null;
  if (!newer && !older) return null;
  return (
    <nav className="cp-pager" aria-label="Phân trang">
      {newer ? <Link rel="prev" href={newer}><ChevronLeft size={14} aria-hidden="true" /> Mới hơn</Link> : <span aria-disabled="true">Mới hơn</span>}
      {older ? <Link rel="next" href={older}>Cũ hơn <ChevronRight size={14} aria-hidden="true" /></Link> : <span aria-disabled="true">Cũ hơn</span>}
    </nav>
  );
}
