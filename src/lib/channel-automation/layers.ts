import type { AutomationRow, StopRow } from "./queries";

/** Remount key for a StopControl / row: its local active+version state is seeded from props once, so scope, version and active flag must be in the key (HUB switch, revalidation, other writer). */
export const stopKey = (s: StopRow | null) => (s ? `${s.scopeId}:${s.version}:${s.active}` : "none");

/**
 * The three separate layers of a channel row (CP08 §19.4). Pure and display-only: it never decides what is sent.
 * No existing authorized read surface exposes the project Auto mode/quota per channel (documented gap, no migration), so a non-blocked configured mode is "not yet resolved", never "running".
 */
export type Layers = {
  config: { label: string; persistent: boolean | null };
  blocks: { reasons: string[]; unknown: boolean };
  effective: { label: string; tone: "neutral" | "amber" | "red" };
};

export function describeLayers(row: Pick<AutomationRow, "config" | "stop" | "status" | "enabled" | "credentialStatus">): Layers {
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
  return { config, blocks: { reasons, unknown }, effective };
}

export const minutesToTime = (m: number | null) => (m === null ? "" : `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`);
export const timeToMinutes = (t: string) => (/^\d{2}:\d{2}$/.test(t) ? Number(t.slice(0, 2)) * 60 + Number(t.slice(3)) : null);
