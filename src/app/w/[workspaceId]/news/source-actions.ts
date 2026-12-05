"use server";

import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { z } from "zod";

import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { listSources, MAX_SCAN_SOURCES } from "@/lib/sports-news/rss-sources";
import { isBuiltinKey, isDuplicateSource, sourceNameSchema, sourceSectionSchema, validateSourceUrl } from "@/lib/sports-news/source-url";
import { createClient } from "@/lib/supabase/server";
import { loadWorkspace } from "../../_lib/load";

/**
 * CP02.1 source management. Server Actions are public endpoints: every action re-checks the session, the workspace role
 * (Owner/Admin) and validates all input; the database re-checks authorization, scope and bounds. No RSS is fetched here
 * and nothing triggers a scan: a change only affects the next scheduled auto scan. Results are generic notice codes.
 */
const keySchema = z.string().regex(/^[a-f0-9]{8}$/);
const fieldsSchema = z.object({ name: sourceNameSchema, section: sourceSectionSchema, url: z.string().max(400) });

async function context(workspaceId: string) {
  const id = z.uuid().parse(workspaceId);
  const path = `/w/${id}/news`;
  const { workspace } = await loadWorkspace(id, path);
  const back = (notice: string): never => redirect(`${path}?tab=sources&notice=${notice}`);
  if (workspace.role !== "owner" && workspace.role !== "admin") back("forbidden");
  const target = sportsControlTarget(workspace.id);
  if (!target) back("unavailable");
  const client = await createClient();
  return { target: target!, client, back, path };
}

async function loadListing(ctx: Awaited<ReturnType<typeof context>>) {
  const { data, error } = await ctx.client.rpc("list_sports_rss_sources", { p_workspace_id: ctx.target.workspaceId, p_project_id: ctx.target.projectId });
  if (error) return ctx.back("unavailable");
  return listSources(data);
}

const NOTICE_BY_REASON = { invalid: "url", not_https: "https", credentials: "url", port: "url", host: "url", private_host: "private" } as const;

export async function addSource(formData: FormData) {
  const ctx = await context(String(formData.get("workspaceId")));
  const fields = fieldsSchema.safeParse({ name: formData.get("name"), section: formData.get("section") || undefined, url: formData.get("url") });
  if (!fields.success) return ctx.back("invalid");
  const checked = validateSourceUrl(fields.data.url);
  if (!checked.ok) return ctx.back(NOTICE_BY_REASON[checked.reason]);
  const listing = await loadListing(ctx);
  if (isDuplicateSource(checked.key, listing.filter((row) => row.status !== "archived").map((row) => row.key))) return ctx.back("duplicate");
  if (listing.filter((row) => row.kind === "custom" && row.status !== "archived").length >= MAX_SCAN_SOURCES - 11) return ctx.back("limit");
  const { error } = await ctx.client.rpc("add_sports_rss_source", {
    p_workspace_id: ctx.target.workspaceId, p_project_id: ctx.target.projectId,
    p_name: fields.data.name, p_section: fields.data.section ?? null, p_url: checked.url, p_feed_key: checked.key,
  });
  revalidatePath(ctx.path);
  return ctx.back(error ? (error.code === "23505" ? "duplicate" : error.code === "54000" ? "limit" : "error") : "added");
}

export async function editSource(formData: FormData) {
  const ctx = await context(String(formData.get("workspaceId")));
  const key = keySchema.safeParse(formData.get("key"));
  const version = z.coerce.number().int().min(1).safeParse(formData.get("version"));
  const fields = fieldsSchema.safeParse({ name: formData.get("name"), section: formData.get("section") || undefined, url: formData.get("url") });
  if (!key.success || !version.success || !fields.success) return ctx.back("invalid");
  const checked = validateSourceUrl(fields.data.url);
  if (!checked.ok) return ctx.back(NOTICE_BY_REASON[checked.reason]);
  const listing = await loadListing(ctx);
  const current = listing.find((row) => row.key === key.data && row.kind === "custom" && row.status !== "archived");
  if (!current) return ctx.back("missing");
  if (isDuplicateSource(checked.key, listing.filter((row) => row.status !== "archived").map((row) => row.key), key.data)) return ctx.back("duplicate");
  const { error } = await ctx.client.rpc("update_sports_rss_source", {
    p_workspace_id: ctx.target.workspaceId, p_project_id: ctx.target.projectId, p_feed_key: key.data, p_expected_version: version.data,
    p_name: fields.data.name, p_section: fields.data.section ?? null, p_url: checked.url, p_new_feed_key: checked.key,
  });
  revalidatePath(ctx.path);
  return ctx.back(error ? (error.code === "40001" ? "changed" : error.code === "23505" ? "duplicate" : "error") : "saved");
}

const statusSchema = z.enum(["active", "disabled", "archived"]);

export async function setSourceStatus(formData: FormData) {
  const ctx = await context(String(formData.get("workspaceId")));
  const key = keySchema.safeParse(formData.get("key"));
  const status = statusSchema.safeParse(formData.get("status"));
  if (!key.success || !status.success) return ctx.back("invalid");
  const kind = isBuiltinKey(key.data) ? "builtin" : "custom";
  if (kind === "builtin" && status.data === "archived") return ctx.back("invalid");
  const listing = await loadListing(ctx);
  const row = listing.find((item) => item.key === key.data && item.status !== "archived");
  if (!row) return ctx.back("missing");
  // Never leave the scan with zero sources (it would look like a failed scan to the scheduler).
  if (status.data !== "active" && row.status === "active" && listing.filter((item) => item.status === "active").length <= 1) return ctx.back("last");
  const { error } = await ctx.client.rpc("set_sports_rss_source_status", {
    p_workspace_id: ctx.target.workspaceId, p_project_id: ctx.target.projectId, p_kind: kind, p_feed_key: key.data, p_status: status.data,
  });
  revalidatePath(ctx.path);
  return ctx.back(error ? "error" : status.data === "archived" ? "archived" : status.data === "disabled" ? "disabled" : "enabled");
}
