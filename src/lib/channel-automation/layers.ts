import type { AutomationRow, StopRow } from "./queries";

/** Remount key for a StopControl / row: its local active+version state is seeded from props once, so scope, version and active flag must be in the key (HUB switch, revalidation, other writer). */
export const stopKey = (s: StopRow | null) => (s ? `${s.scopeId}:${s.version}:${s.active}` : "none");

/**
 * The three separate layers of a channel row (CP08 §19.4). Pure and display-only: it never decides what is sent.
 * The project/effective mode and quota come from cp08_read_effective_state (7.1-A, informational snapshot); without it a non-blocked configured mode stays "Không xác định", never "running".
 */
export type Layers = {
  config: { label: string; persistent: boolean | null };
  blocks: { reasons: string[]; unknown: boolean };
  effective: { label: string; tone: "neutral" | "amber" | "red" };
};

const BLOCKER_LABEL: Record<string, string> = {
  cp08_off: "Gửi chưa được bật cho HUB", stopped_hub: "Emergency Stop HUB", stopped_group: "Emergency Stop nhóm kênh", stopped_channel: "Emergency Stop kênh", stop_state_missing: "Trạng thái Stop không đọc được",
  mode_off: "Mode project/kênh đang Tắt", channel_ineligible: "Route/đích/kênh/credential chưa hợp lệ", auto_window_expired: "Cửa sổ Auto hết hạn hoặc chưa có", auto_not_opted_in: "Kênh chưa opt-in Auto liên tục",
  not_scheduled: "Ngoài lịch / chưa đủ khoảng cách tối thiểu", quota_exhausted: "Hết hạn mức hoặc thiếu hạn mức bắt buộc",
};
const MODE_LABEL = { off: "Tắt", semi: "Semi", auto: "Auto" } as const;

export function describeLayers(row: Pick<AutomationRow, "config" | "stop" | "status" | "enabled" | "credentialStatus"> & { effective?: AutomationRow["effective"] }): Layers {
  const c = row.config;
  const mode = c && c.participates ? c.configured_mode : "off";
  const config = mode === "off" ? { label: c ? "Cấu hình: Tắt" : "Chưa cấu hình (mặc định Tắt)", persistent: null }
    : mode === "semi" ? { label: "Cấu hình: Semi (cần duyệt)", persistent: null }
    : c?.auto_persistent_opt_in ? { label: "Cấu hình: Auto liên tục (đã opt-in)", persistent: true }
    : { label: "Cấu hình: Auto có thời hạn (cửa sổ tối đa 8 giờ)", persistent: false };

  const reasons: string[] = [];
  if (row.stop.hub) reasons.push("Emergency Stop HUB");
  if (row.stop.group) reasons.push("Emergency Stop nhóm kênh");
  if (row.stop.channel) reasons.push("Emergency Stop kênh");
  if (row.status === "archived") reasons.push("Kênh đã lưu trữ");
  if (!row.enabled) reasons.push("Kênh đang tắt trong Channel Management");
  if (row.credentialStatus !== "active") reasons.push("Chưa có credential hợp lệ");
  const unknown = row.stop.hub === null || row.stop.group === null || row.stop.channel === null;

  const effective: Layers["effective"] = mode === "off" ? { label: "Hiệu lực: Tắt", tone: "neutral" }
    : reasons.length > 0 ? { label: "Hiệu lực: Bị chặn", tone: "red" }
    : unknown ? { label: "Hiệu lực: Không xác định", tone: "amber" }
    : { label: "Hiệu lực: — Không xác định (chưa có nguồn đọc an toàn cho mode/quota của project)", tone: "amber" };
  // Authoritative snapshot wins when readable; otherwise the conservative layers above stand. Informational only: "no known blocker" is never "running"/"allowed".
  const e = row.effective;
  if (e) {
    if (e.status === "blocked") {
      const r = BLOCKER_LABEL[e.blocker ?? ""] ?? "Bị chặn";
      return { config, blocks: { reasons: reasons.includes(r) ? reasons : [...reasons, r], unknown: false }, effective: { label: `Hiệu lực: ${MODE_LABEL[e.effectiveMode]} nhưng bị chặn`, tone: "red" } };
    }
    return { config, blocks: { reasons, unknown }, effective: e.effectiveMode === "off" ? { label: "Hiệu lực: Tắt", tone: "neutral" }
      : { label: `Hiệu lực: ${MODE_LABEL[e.effectiveMode]} — chưa phát hiện chặn (ảnh chụp thông tin, không phải cho phép gửi)`, tone: "amber" } };
  }
  return { config, blocks: { reasons, unknown }, effective };
}

/** Quota line of the effective snapshot; unreadable/partial/missing never become a number. */
export function describeQuota(e: AutomationRow["effective"]): string {
  if (!e) return "Hạn mức hiệu lực: — Không xác định";
  const q = e.quota;
  if (q.status === "cap_missing") return "Hạn mức hiệu lực: thiếu hạn mức bắt buộc (bị từ chối)";
  if (q.remaining === null) return "Hạn mức hiệu lực: — Không xác định";
  return `Hạn mức hiệu lực hôm nay (giờ Dubai): còn ${q.remaining}${q.partial ? " (một phần: không gồm tổng project)" : ""}${q.status === "exhausted" ? " — đã hết" : ""}`;
}

export const minutesToTime = (m: number | null) => (m === null ? "" : `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`);
export const timeToMinutes = (t: string) => (/^\d{2}:\d{2}$/.test(t) ? Number(t.slice(0, 2)) * 60 + Number(t.slice(3)) : null);
