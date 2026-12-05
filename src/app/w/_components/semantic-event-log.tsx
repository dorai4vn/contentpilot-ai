import type { recentEventDecisions } from "../_lib/football-news";

type Decisions = Awaited<ReturnType<typeof recentEventDecisions>>;

const REASON_LABELS: Record<string, string> = {
  same_event_key: "Cùng sự kiện",
  date_within_window: "Cùng thời điểm",
  same_event_cluster: "Cùng cụm sự kiện (kiểm tra lại ở DB)",
  same_team_pair: "Cùng cặp đội",
  same_person: "Cùng cầu thủ/HLV",
  same_person_alias: "Cùng người (khớp họ + cùng CLB)",
  same_match_report: "Bản tin lại về cùng trận",
  stale_preview_after_result: "Nhận định đăng sau khi có kết quả",
  no_new_information: "Không có thông tin mới",
  same_run_weaker_report: "Bản yếu hơn trong cùng lượt quét",
  score_changed: "Tỷ số thay đổi",
  event_type_changed: "Từ nhận định sang kết quả",
  status_upgraded: "Tin đồn → chính thức",
  new_material_facts: "Có dữ kiện mới (thời gian nghỉ, phí, hợp đồng, bảng xếp hạng…)",
  fact_changed: "Dữ kiện thay đổi (cần người duyệt)",
  same_run_follow_up: "Diễn biến tiếp theo trong cùng lượt quét",
};

/** Structured evidence of semantic skips and follow-ups, shown next to the news feed (read-only). */
export function SemanticEventLog({ items }: { items: Decisions }) {
  if (!items.length) return <div className="football-empty">Chưa có tin nào bị bỏ qua hoặc được nối tiếp theo sự kiện.</div>;
  return (
    <div className="cp-dedup-wrap">
      <table className="cp-dedup">
        <thead>
          <tr><th scope="col">Thời gian</th><th scope="col">Quyết định</th><th scope="col">Tin / sự kiện</th><th scope="col">Lý do</th></tr>
        </thead>
        <tbody>
          {items.map((item) => (
            <tr key={`${item.source_url}-${item.decision}`}>
              <td className="cp-dedup-time"><time dateTime={item.created_at}>{new Date(item.created_at).toLocaleString("vi-VN", { timeZone: "Asia/Ho_Chi_Minh", dateStyle: "short", timeStyle: "short" })}</time></td>
              <td className="cp-dedup-decision"><strong>{item.decision === "follow_up" ? "Tin nối tiếp" : "Trùng tin"}</strong></td>
              <td className="cp-dedup-title">{item.matchedTitle ?? item.matchedSourceUrl ?? item.source_url}</td>
              <td className="cp-dedup-reason">{item.reasons.map((reason, i) => (
                <span key={`${reason.code}-${i}`} title={reason.detail ?? undefined}>{i > 0 ? " · " : ""}{REASON_LABELS[reason.code] ?? reason.code}</span>
              ))}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
