import "server-only";

import { createClient } from "@/lib/supabase/server";

/**
 * HUB registry (CP03). Reads run as the user (RLS: members see active HUBs, Owner/Admin also archived ones). Writes only
 * call the Owner/Admin RPCs; there is no delete. A HUB is always looked up by (workspace_id, id), so an id from another
 * workspace is simply "not found".
 */
export type Hub = {
  id: string;
  workspaceId: string;
  projectId: string;
  name: string;
  slug: string;
  description: string | null;
  status: "active" | "archived";
  /** inert = created by CP03: no automation, channel, credential, RSS or publishing. false = the existing Football HUB. */
  inert: boolean;
  createdAt: string;
};

const COLUMNS = "id, workspace_id, project_id, name, slug, description, status, inert, created_at";
export const HUB_LIMIT = 50;

type Row = { id: string; workspace_id: string; project_id: string; name: string; slug: string; description: string | null;
  status: "active" | "archived"; inert: boolean; created_at: string };

const toHub = (r: Row): Hub => ({ id: r.id, workspaceId: r.workspace_id, projectId: r.project_id, name: r.name, slug: r.slug,
  description: r.description, status: r.status, inert: r.inert, createdAt: r.created_at });

export async function listHubs(workspaceId: string): Promise<Hub[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("hubs").select(COLUMNS).eq("workspace_id", workspaceId)
    .order("created_at", { ascending: true }).order("id").limit(HUB_LIMIT);
  if (error) throw new Error("Could not load HUBs");
  return (data ?? []).map(toHub);
}

export async function getHub(workspaceId: string, hubId: string): Promise<Hub | null> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("hubs").select(COLUMNS).eq("workspace_id", workspaceId).eq("id", hubId).maybeSingle();
  if (error) throw new Error("Could not load HUB");
  return data ? toHub(data) : null;
}

export type HubWriteError = "forbidden" | "not_found" | "archived" | "duplicate" | "limit" | "invalid" | "failed";

/** Maps a database error to a safe code; the raw message is never shown. */
export function toHubWriteError(error: { code?: string } | null): HubWriteError {
  switch (error?.code) {
    case "42501": return "forbidden";
    case "CP404": return "not_found";
    case "23505": return "duplicate";
    case "54000": return "limit";
    case "22023": return "invalid";
    default: return "failed";
  }
}

export async function createHub(workspaceId: string, input: { name: string; slug: string; description: string | null }):
  Promise<{ id: string } | { error: HubWriteError }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("create_hub", { p_workspace_id: workspaceId, p_name: input.name, p_slug: input.slug, p_description: input.description });
  if (error || !data) return { error: toHubWriteError(error) };
  return { id: data };
}

export async function updateHub(workspaceId: string, hubId: string, input: { name: string; description: string | null }):
  Promise<{ error?: HubWriteError }> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("update_hub", { p_workspace_id: workspaceId, p_hub_id: hubId, p_name: input.name, p_description: input.description });
  return error ? { error: toHubWriteError(error) } : {};
}

export async function archiveHub(workspaceId: string, hubId: string): Promise<{ error?: HubWriteError }> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("archive_hub", { p_workspace_id: workspaceId, p_hub_id: hubId });
  return error ? { error: toHubWriteError(error) } : {};
}
