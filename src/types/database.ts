/**
 * Database types for the Supabase client, matching supabase/migrations.
 * Once a Supabase project is linked, this file can be regenerated with:
 *   npx supabase gen types typescript --project-id <ref> --schema public > src/types/database.ts
 */

export type WorkspaceRole = "owner" | "admin" | "member";

/** `published` is set only by approve_publish_request() (M4 human approval). */
export type ContentPostStatus = "draft" | "ready" | "published";

export type ContentChangeSource = "user" | "agent";

export type AgentActionKind = "read" | "create" | "update" | "publish_request" | "unknown";
export type AgentActionStatus = "success" | "error" | "skipped";
export type AgentActionField = "title" | "body" | "scheduled_for";

export type PublishRequestStatus = "pending" | "approved" | "rejected" | "cancelled";
export type PublishRequestCancelReason = "withdrawn" | "post_changed" | "expired";
export type PublishRequestEvent = "requested" | "approved" | "rejected" | "cancelled" | "published";

export type PublishingDestinationKind = "internal" | "telegram" | "discord" | "facebook";
export type PublishingDestinationStatus = "active" | "disabled";
export type PublishDeliveryStatus = "queued" | "sending" | "succeeded" | "failed" | "cancelled";

export type PublishingDestinationRow = {
  id: string;
  workspace_id: string;
  kind: PublishingDestinationKind;
  name: string;
  target_ref: string | null;
  channel_id?: string | null;
  status: PublishingDestinationStatus;
  created_by: string | null;
  created_at: string;
  updated_at: string;
};

export type PublishDeliveryRow = {
  id: string;
  workspace_id: string;
  request_id: string;
  destination_id: string;
  post_id: string;
  post_version: number;
  status: PublishDeliveryStatus;
  attempt_count: number;
  next_attempt_at: string | null;
  external_post_id: string | null;
  last_error_code: string | null;
  idempotency_key: string;
  created_at: string;
  updated_at: string;
  completed_at: string | null;
};

export type ContentPublishRequestRow = {
  id: string;
  workspace_id: string;
  post_id: string;
  /** M4.6a: the one destination this request (and its approval) is for. */
  destination_id: string;
  post_version: number;
  status: PublishRequestStatus;
  request_source: ContentChangeSource;
  agent_turn_id: string | null;
  reason: string | null;
  requested_by: string | null;
  requested_at: string;
  expires_at: string;
  decided_by: string | null;
  decided_at: string | null;
  decision_note: string | null;
  cancel_reason: PublishRequestCancelReason | null;
};

export type ContentPostRow = {
  id: string;
  workspace_id: string;
  project_id: string;
  title: string;
  body: string;
  status: ContentPostStatus;
  scheduled_for: string | null;
  published_at: string | null;
  version: number;
  last_change_source: ContentChangeSource;
  created_by: string | null;
  updated_by: string | null;
  archived_at: string | null;
  created_at: string;
  updated_at: string;
};

export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[];

export type Database = {
  public: {
    Tables: {
      workspaces: {
        Row: {
          id: string;
          name: string;
          created_by: string;
          created_at: string;
          updated_at: string;
        };
        Insert: {
          id?: string;
          name: string;
          created_by?: string;
          created_at?: string;
          updated_at?: string;
        };
        Update: {
          name?: string;
        };
        Relationships: [];
      };
      workspace_members: {
        Row: {
          workspace_id: string;
          user_id: string;
          role: WorkspaceRole;
          created_at: string;
        };
        Insert: {
          workspace_id: string;
          user_id: string;
          role?: WorkspaceRole;
          created_at?: string;
        };
        Update: {
          role?: WorkspaceRole;
        };
        Relationships: [
          {
            foreignKeyName: "workspace_members_workspace_id_fkey";
            columns: ["workspace_id"];
            isOneToOne: false;
            referencedRelation: "workspaces";
            referencedColumns: ["id"];
          },
        ];
      };
      sports_news_revision_photos: {
        Row: {
          post_id: string;
          post_version: number;
          image_base64: string;
          source_url: string;
          license: string;
          author: string | null;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      sports_news_items: {
        Row: {
          workspace_id: string;
          project_id: string;
          source_url: string;
          headline_key: string;
          score: number;
          post_id: string | null;
          image_base64: string | null;
          has_image: boolean;
          assessment: Json | null;
          event_key: string | null;
          cluster_key: string | null;
          event_identity: Json | null;
          manual_review_reason: "unresolved_identity" | "follow_up" | "reconsidered" | "uncertain_facts" | null;
          review_notice_sent_at: string | null;
          review_notice_claim: string | null;
          review_notice_claimed_at: string | null;
          created_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      sports_news_event_matches: {
        Row: {
          id: string; workspace_id: string; project_id: string; source_url: string; headline_key: string;
          decision: "duplicate" | "follow_up"; event_key: string; matched_event_key: string | null;
          reasons: Json; evidence: Json; created_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      sports_news_scoring_configs: {
        Row: {
          workspace_id: string; project_id: string; version: number; threshold: number;
          reach_weight: number; importance_weight: number; freshness_weight: number; engagement_weight: number;
          fallback_mode: "highest" | "strict"; updated_by: string | null; updated_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      content_projects: {
        Row: {
          id: string;
          workspace_id: string;
          name: string;
          description: string | null;
          created_by: string | null;
          archived_at: string | null;
          created_at: string;
          updated_at: string;
        };
        // Only these columns are granted to `authenticated` for INSERT.
        Insert: {
          id?: string;
          workspace_id: string;
          name: string;
          description?: string | null;
        };
        // Only these columns are granted for UPDATE (owners/admins via RLS).
        Update: {
          name?: string;
          description?: string | null;
          archived_at?: string | null;
        };
        Relationships: [
          {
            foreignKeyName: "content_projects_workspace_id_fkey";
            columns: ["workspace_id"];
            isOneToOne: false;
            referencedRelation: "workspaces";
            referencedColumns: ["id"];
          },
        ];
      };
      hubs: {
        Row: {
          id: string;
          workspace_id: string;
          project_id: string;
          name: string;
          slug: string;
          description: string | null;
          status: "active" | "archived";
          inert: boolean;
          created_by: string | null;
          archived_at: string | null;
          created_at: string;
          updated_at: string;
        };
        // Read-only for API roles: every write goes through create_hub / update_hub / archive_hub (Owner/Admin).
        Insert: never;
        Update: never;
        Relationships: [];
      };
      hub_members: {
        Row: { workspace_id: string; hub_id: string; user_id: string; role: "viewer" | "manager"; granted_by: string | null; created_at: string; updated_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      hub_audit_events: {
        Row: { id: string; workspace_id: string; hub_id: string; actor_id: string | null; action: string; target_id: string | null; detail: string | null; created_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      channel_groups: {
        Row: { id: string; workspace_id: string; hub_id: string; name: string; platform: "telegram" | "discord" | "facebook" | null; brand: string | null; status: "active" | "archived"; created_by: string | null; created_at: string; updated_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      social_channels: {
        Row: {
          id: string; workspace_id: string; hub_id: string; platform: "telegram" | "discord" | "facebook"; name: string; target_ref: string;
          status: "active" | "archived"; enabled: boolean; credential_status: "none" | "active" | "revoked"; credential_version: number;
          credential_updated_at: string | null; health_status: "unknown" | "ok" | "degraded" | "failing"; health_code: string | null;
          identity_status: "unknown" | "ok" | "failed"; target_status: "unknown" | "ok" | "failed";
          publish_permission: "unverified" | "indicated" | "denied"; last_health_at: string | null; created_by: string | null; created_at: string; updated_at: string;
        };
        // Read-only for API roles; no credential column exists here (ciphertext lives in an unreadable table).
        Insert: never;
        Update: never;
        Relationships: [];
      };
      channel_brand_assignments: {
        Row: { workspace_id: string; hub_id: string; channel_id: string; brand_key: string; assigned_by: string | null; created_at: string; updated_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      content_profiles: {
        Row: { id: string; workspace_id: string; hub_id: string; scope: "hub" | "platform" | "brand" | "channel"; platform: "telegram" | "discord" | "facebook" | null; brand_key: string | null;
          channel_id: string | null; name: string; status: "active" | "archived"; current_revision: number; created_by: string | null; created_at: string; updated_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      content_profile_revisions: {
        Row: { workspace_id: string; hub_id: string; profile_id: string; revision: number; kind: "create" | "edit" | "rule_toggle" | "editorial_all_off" | "editorial_all_on" | "restore_defaults";
          rules: Json; rules_hash: string; created_by: string | null; created_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      content_profile_snapshots: {
        Row: { id: string; workspace_id: string; hub_id: string; channel_id: string; platform: string; brand_key: string | null; policy_version: string; policy_hash: string;
          ancestry_hash: string; created_by: string | null; created_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      channel_group_members: {
        Row: { workspace_id: string; hub_id: string; group_id: string; channel_id: string; added_by: string | null; created_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      // CP06 immutable revision (HUB-viewer RLS select). Only the columns the Phase 7 review reads are typed here.
      cv_variant_revisions: {
        Row: { workspace_id: string; hub_id: string; variant_id: string; revision: number; rendered_text: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      cp08_approvals: {
        Row: { id: string; workspace_id: string; hub_id: string; variant_id: string; revision: number; story_id: string; channel_id: string; platform: "telegram" | "discord" | "facebook";
          snapshot_id: string; content_sha256: string; status: "pending" | "approved" | "rejected" | "revoked" | "consumed"; approver_id: string | null;
          revision_author_id: string | null; self_approved: boolean; consumed_by_delivery: string | null; created_at: string; decided_at: string | null; consumed_at: string | null };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      cp08_stops: {
        Row: { workspace_id: string; hub_id: string; scope_kind: "hub" | "group" | "channel"; group_id: string | null; channel_id: string | null; scope_id: string;
          active: boolean; version: number; reason_code: string | null; set_by: string | null; set_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      cp08_channel_automation: {
        Row: { workspace_id: string; hub_id: string; channel_id: string; participates: boolean; configured_mode: "off" | "semi" | "auto"; auto_persistent_opt_in: boolean;
          window_start_min: number | null; window_end_min: number | null; days_mask: number; min_gap_minutes: number; daily_quota: number; version: number;
          updated_by: string | null; created_at: string; updated_at: string };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      content_posts: {
        Row: ContentPostRow;
        // Only these columns are granted to `authenticated` for INSERT.
        Insert: {
          id?: string;
          workspace_id: string;
          project_id: string;
          title: string;
          body?: string;
          status?: Exclude<ContentPostStatus, "published">;
          scheduled_for?: string | null;
          last_change_source?: ContentChangeSource;
        };
        // No UPDATE privilege: use the update/archive/restore RPCs.
        Update: { [_ in never]: never };
        Relationships: [
          {
            foreignKeyName: "content_posts_project_fkey";
            columns: ["workspace_id", "project_id"];
            isOneToOne: false;
            referencedRelation: "content_projects";
            referencedColumns: ["workspace_id", "id"];
          },
        ];
      };
      content_post_versions: {
        Row: {
          id: string;
          workspace_id: string;
          post_id: string;
          version: number;
          title: string;
          body: string;
          status: ContentPostStatus;
          scheduled_for: string | null;
          archived_at: string | null;
          changed_by: string | null;
          change_source: ContentChangeSource;
          created_at: string;
        };
        // Append-only, written by a database trigger.
        Insert: { [_ in never]: never };
        Update: { [_ in never]: never };
        Relationships: [
          {
            foreignKeyName: "content_post_versions_post_fkey";
            columns: ["workspace_id", "post_id"];
            isOneToOne: false;
            referencedRelation: "content_posts";
            referencedColumns: ["workspace_id", "id"];
          },
        ];
      };
      agent_actions: {
        Row: {
          id: string;
          workspace_id: string;
          user_id: string | null;
          turn_id: string;
          tool: string;
          kind: AgentActionKind;
          status: AgentActionStatus;
          error_code: string | null;
          project_id: string | null;
          post_id: string | null;
          version_before: number | null;
          version_after: number | null;
          fields: AgentActionField[] | null;
          /** M4.6c: the publish request a publish_request row describes. */
          request_id: string | null;
          created_at: string;
        };
        // Only these columns are granted for INSERT; user_id and created_at are set by the database.
        Insert: {
          workspace_id: string;
          turn_id: string;
          tool: string;
          kind: AgentActionKind;
          status: AgentActionStatus;
          error_code?: string | null;
          project_id?: string | null;
          post_id?: string | null;
          version_before?: number | null;
          version_after?: number | null;
          fields?: AgentActionField[] | null;
          request_id?: string | null;
        };
        // Append-only.
        Update: { [_ in never]: never };
        Relationships: [
          {
            foreignKeyName: "agent_actions_workspace_id_fkey";
            columns: ["workspace_id"];
            isOneToOne: false;
            referencedRelation: "workspaces";
            referencedColumns: ["id"];
          },
        ];
      };
      publishing_destinations: {
        Row: PublishingDestinationRow;
        // Owners/admins (RLS); only these columns are granted.
        Insert: { workspace_id: string; kind: PublishingDestinationKind; name: string; target_ref?: string | null };
        Update: { name?: string; status?: PublishingDestinationStatus; target_ref?: string | null };
        Relationships: [
          {
            foreignKeyName: "publishing_destinations_workspace_id_fkey";
            columns: ["workspace_id"];
            isOneToOne: false;
            referencedRelation: "workspaces";
            referencedColumns: ["id"];
          },
        ];
      };
      publish_deliveries: {
        Row: PublishDeliveryRow;
        // Written only by approve_publish_request (and, in M5, a server-side worker).
        Insert: { [_ in never]: never };
        Update: { [_ in never]: never };
        Relationships: [
          {
            foreignKeyName: "publish_deliveries_request_fkey";
            columns: ["workspace_id", "request_id"];
            isOneToOne: true;
            referencedRelation: "content_publish_requests";
            referencedColumns: ["workspace_id", "id"];
          },
        ];
      };
      user_profiles: {
        Row: { user_id: string; display_name: string; created_at: string; updated_at: string };
        // Only display_name is granted; user_id is set from auth.uid() by a trigger.
        Insert: { display_name: string };
        Update: { display_name?: string };
        Relationships: [];
      };
      content_publish_requests: {
        Row: ContentPublishRequestRow;
        // Written only by the publish RPCs.
        Insert: { [_ in never]: never };
        Update: { [_ in never]: never };
        Relationships: [
          {
            foreignKeyName: "content_publish_requests_post_fkey";
            columns: ["workspace_id", "post_id"];
            isOneToOne: false;
            referencedRelation: "content_posts";
            referencedColumns: ["workspace_id", "id"];
          },
        ];
      };
      content_publish_request_events: {
        Row: {
          id: string;
          workspace_id: string;
          request_id: string;
          post_id: string;
          post_version: number;
          event: PublishRequestEvent;
          cancel_reason: PublishRequestCancelReason | null;
          actor_id: string | null;
          actor_source: ContentChangeSource | null;
          created_at: string;
        };
        // Append-only, written by database triggers and approve_publish_request().
        Insert: { [_ in never]: never };
        Update: { [_ in never]: never };
        Relationships: [
          {
            foreignKeyName: "content_publish_request_events_request_fkey";
            columns: ["workspace_id", "request_id"];
            isOneToOne: false;
            referencedRelation: "content_publish_requests";
            referencedColumns: ["workspace_id", "id"];
          },
          {
            foreignKeyName: "content_publish_request_events_post_fkey";
            columns: ["workspace_id", "post_id"];
            isOneToOne: false;
            referencedRelation: "content_posts";
            referencedColumns: ["workspace_id", "id"];
          },
        ];
      };
    };
    Views: { [_ in never]: never };
    Functions: {
      set_sports_news_scoring_config: {
        Args: { p_workspace_id: string; p_project_id: string; p_threshold: number; p_reach_weight: number; p_importance_weight: number; p_freshness_weight: number; p_engagement_weight: number; p_fallback_mode: "highest" | "strict" };
        Returns: number;
      };
      read_sports_auto_publish_control: {
        Args: { p_workspace_id: string; p_project_id: string; p_destination_id: string };
        Returns: { id: string; starts_at: string; ends_at: string | null; max_per_slot: number; max_per_window: number; persistent: boolean; max_per_day: number }[];
      };
      set_sports_auto_publish_control: {
        Args: { p_workspace_id: string; p_project_id: string; p_destination_id: string; p_enabled: boolean; p_hours: number; p_slot_limit: number; p_window_limit: number };
        Returns: boolean;
      };
      get_sports_auto_publish_window: {
        Args: { p_workspace_id: string; p_project_id: string; p_destination_id: string };
        Returns: { id: string; starts_at: string; ends_at: string | null; persistent: boolean }[];
      };
      get_sports_automation_mode: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: { mode: string; daily_quota: number; version: number; updated_at: string | null; scan_interval_hours: number; posts_per_scan: number; last_scan_at: string | null }[];
      };
      list_sports_automation_events: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: { from_mode: string; to_mode: string; daily_quota: number; created_at: string; scan_interval_hours: number | null; posts_per_scan: number | null }[];
      };
      purge_sports_automation_history: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: number;
      };
      set_sports_automation_mode: {
        Args: { p_workspace_id: string; p_project_id: string; p_destination_id: string; p_mode: string; p_daily_quota: number; p_scan_interval_hours?: number | null; p_posts_per_scan?: number | null };
        Returns: number;
      };
      list_sports_rss_sources: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: { kind: string; feed_key: string; name: string | null; section: string | null; url: string | null; status: string; version: number; updated_at: string }[];
      };
      add_sports_rss_source: {
        Args: { p_workspace_id: string; p_project_id: string; p_name: string; p_section: string | null; p_url: string; p_feed_key: string };
        Returns: string;
      };
      update_sports_rss_source: {
        Args: { p_workspace_id: string; p_project_id: string; p_feed_key: string; p_expected_version: number; p_name: string; p_section: string | null; p_url: string; p_new_feed_key: string };
        Returns: number;
      };
      set_sports_rss_source_status: {
        Args: { p_workspace_id: string; p_project_id: string; p_kind: string; p_feed_key: string; p_status: string };
        Returns: number;
      };
      begin_sports_scan: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: { due: boolean; posts_per_scan: number; scan_interval_hours: number; is_retry: boolean }[];
      };
      start_sports_run: {
        Args: { p_workspace_id: string; p_project_id: string; p_kind: string; p_is_retry: boolean };
        Returns: string;
      };
      update_sports_run: {
        Args: { p_workspace_id: string; p_project_id: string; p_run_id: string; p_stage: string | null; p_counters: Json; p_outcome: string | null; p_reason: string | null };
        Returns: undefined;
      };
      record_sports_run_feed: {
        Args: { p_workspace_id: string; p_project_id: string; p_run_id: string; p_feed_index: number; p_state: string; p_duration_ms: number; p_accepted: number | null; p_feed_key?: string | null; p_failure?: string | null };
        Returns: undefined;
      };
      record_sports_run_event: {
        Args: { p_workspace_id: string; p_project_id: string; p_run_id: string; p_stage: string; p_code: string; p_data: Json };
        Returns: undefined;
      };
      get_sports_automation_monitor: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: Json;
      };
      get_publish_request_image_gates: {
        Args: { p_workspace_id: string; p_items: Json };
        Returns: { request_id: string; gate: string; reason: string | null }[];
      };
      get_sports_publication_analytics: {
        Args: { p_workspace_id: string; p_project_id: string; p_days?: number };
        Returns: Json;
      };
      finish_sports_scan: {
        Args: { p_workspace_id: string; p_project_id: string; p_ok: boolean };
        Returns: undefined;
      };
      claim_sports_auto_publish: {
        Args: { p_workspace_id: string; p_project_id: string; p_destination_id: string; p_post_id: string };
        Returns: { id: string; starts_at: string; ends_at: string | null; target_ref: string; created_at: string; persistent: boolean }[];
      };
      finish_sports_auto_publish: {
        Args: { p_workspace_id: string; p_id: string; p_external_id: string | null; p_error_code: string | null };
        Returns: boolean;
      };
      record_sports_news_event_assessment: {
        Args: Database["public"]["Functions"]["record_sports_news_assessment"]["Args"] & { p_event: Json };
        Returns: string | null;
      };
      record_sports_news_event_duplicate: {
        Args: { p_workspace_id: string; p_project_id: string; p_source_url: string; p_headline_key: string; p_event: Json };
        Returns: boolean;
      };
      record_sports_news_assessment: {
        Args: Database["public"]["Functions"]["record_sports_news"]["Args"] & { p_assessment: Json };
        Returns: string | null;
      };
      record_sports_news: {
        Args: {
          p_workspace_id: string;
          p_project_id: string;
          p_source_url: string;
          p_headline_key: string;
          p_score: number;
          p_title: string | null;
          p_body: string | null;
          p_image: string | null;
          p_reason: string | null;
          p_destinations: string[];
        };
        Returns: string | null;
      };
      claim_sports_news_review_notices: {
        Args: { p_workspace_id: string; p_project_id: string };
        Returns: Array<{ post_id: string; claim_id: string; title: string; score: number; request_ids: string[] }>;
      };
      finish_sports_news_review_notice: {
        Args: { p_workspace_id: string; p_post_id: string; p_claim_id: string; p_sent: boolean };
        Returns: boolean;
      };
      claim_social_deliveries: {
        Args: { p_workspace_id: string; p_destinations: string[] };
        Returns: Array<{
          id: string;
          destination_id: string;
          kind: string;
          target_ref: string;
          idempotency_key: string;
          post_id: string;
          post_version: number;
          title: string;
          body: string;
        }>;
      };
      attest_sports_image: {
        Args: { p_workspace_id: string; p_post_id: string; p_post_version: number; p_policy_version: string; p_expected_sha256: string };
        Returns: boolean;
      };
      verify_sports_image: {
        Args: { p_workspace_id: string; p_post_id: string; p_post_version: number; p_sha256: string };
        Returns: boolean;
      };
      record_sports_image_skip: {
        Args: {
          p_workspace_id: string;
          p_project_id: string;
          p_post_id: string;
          p_post_version: number;
          p_destination_id: string;
          p_stage: string;
          p_reason: string;
        };
        Returns: undefined;
      };
      finish_social_delivery: {
        Args: {
          p_workspace_id: string;
          p_id: string;
          p_external_id: string | null;
          p_error_code: string | null;
        };
        Returns: boolean;
      };
      health_check: {
        Args: Record<PropertyKey, never>;
        Returns: Json;
      };
      is_workspace_member: {
        Args: { p_workspace_id: string };
        Returns: boolean;
      };
      has_workspace_role: {
        Args: { p_workspace_id: string; p_roles: WorkspaceRole[] };
        Returns: boolean;
      };
      grant_hub_member: { Args: { p_workspace_id: string; p_hub_id: string; p_user_id: string; p_role: "viewer" | "manager" }; Returns: undefined };
      list_workspace_member_identities: { Args: { p_workspace_id: string }; Returns: { user_id: string; display_name: string | null; email: string | null }[] };
      get_sports_delivery_route: { Args: { p_workspace_id: string; p_project_id: string }; Returns: { route: "legacy" | "dynamic"; channel_id: string | null; version: number }[] };
      revalidate_route_send: { Args: { p_workspace_id: string; p_destination_id: string; p_route_version?: number | null; p_credential_version?: number | null }; Returns: string };
      read_route_channel_credential: { Args: { p_workspace_id: string; p_project_id: string }; Returns: { route_version: number; channel_id: string; hub_id: string; destination_id: string; target_ref: string; credential_version: number; key_id: string; ciphertext: string }[] };
      set_sports_delivery_route: { Args: { p_workspace_id: string; p_project_id: string; p_route: "legacy" | "dynamic"; p_channel_id?: string | null }; Returns: number };
      revoke_hub_member: { Args: { p_workspace_id: string; p_hub_id: string; p_user_id: string }; Returns: undefined };
      // multi-channel P1 (design §3.6): ok:false carries code fanout_cap_reached | channel_ineligible | route_not_dynamic | channel_failing | facebook_app_review_pending (P4b)
      set_route_channel_enabled: { Args: { p_workspace_id: string; p_channel_id: string; p_enabled: boolean }; Returns: Json };
      set_fanout_cap: { Args: { p_workspace_id: string; p_cap: number }; Returns: Json };
      // multi-channel P4c: Owner-only Facebook App Review flag; set ok:false carries code facebook_channels_enabled
      get_facebook_app_review: { Args: { p_workspace_id: string }; Returns: Json };
      /** FB1: pending "pick your Pages" session (HUB manager; read/consume creator-only). pages = [{page_id, name, eligible, reason}]. */
      create_facebook_connect_session: { Args: { p_workspace_id: string; p_hub_id: string; p_pages: Json; p_key_id: string; p_ciphertext: string }; Returns: string };
      read_facebook_connect_session: { Args: { p_workspace_id: string; p_hub_id: string; p_session_id: string }; Returns: { pages: Json; key_id: string; ciphertext: string; expires_at: string }[] };
      consume_facebook_connect_session: { Args: { p_workspace_id: string; p_hub_id: string; p_session_id: string }; Returns: boolean };
      set_facebook_app_review: { Args: { p_workspace_id: string; p_approved: boolean }; Returns: Json };
      // multi-channel P2a (design §3.6): worker-only
      read_fanout_channel_credentials: {
        Args: { p_workspace_id: string; p_project_id: string; p_after_id?: string | null; p_limit?: number };
        Returns: {
          route_version: number; channel_id: string; hub_id: string; destination_id: string; platform: "telegram" | "discord" | "facebook";
          target_ref: string; credential_version: number; key_id: string; ciphertext: string;
        }[];
      };
      report_channel_failure: {
        Args: { p_workspace_id: string; p_channel_id: string; p_class: "E1" | "E2" | "E3" | "E4" | "E5" | "E6"; p_code: string };
        Returns: Json;
      };
      create_channel: { Args: { p_workspace_id: string; p_hub_id: string; p_platform: string; p_name: string; p_target_ref: string }; Returns: string };
      update_channel: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string; p_name: string }; Returns: undefined };
      set_channels_status: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_ids: string[]; p_status: "active" | "archived" }; Returns: number };
      create_channel_group: { Args: { p_workspace_id: string; p_hub_id: string; p_name: string; p_platform?: string | null; p_brand?: string | null }; Returns: string };
      update_channel_group: { Args: { p_workspace_id: string; p_hub_id: string; p_group_id: string; p_name: string }; Returns: undefined };
      set_channel_group_status: { Args: { p_workspace_id: string; p_hub_id: string; p_group_id: string; p_status: "active" | "archived" }; Returns: undefined };
      change_group_members: { Args: { p_workspace_id: string; p_hub_id: string; p_group_id: string; p_channel_ids: string[]; p_action: "add" | "remove" }; Returns: number };
      next_credential_version: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string }; Returns: number };
      store_channel_credential: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string; p_version: number; p_key_id: string; p_ciphertext: string }; Returns: undefined };
      revoke_channel_credential: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string }; Returns: undefined };
      read_channel_credential_ciphertext: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string }; Returns: { version: number; key_id: string; ciphertext: string }[] };
      record_channel_health: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string; p_credential_version: number; p_health: string; p_code: string | null; p_identity: string; p_target: string; p_publish: string }; Returns: undefined };
      create_content_profile: { Args: { p_workspace_id: string; p_hub_id: string; p_scope: string; p_platform: string | null; p_brand_key: string | null; p_channel_id: string | null; p_name: string; p_use_preset?: boolean }; Returns: string };
      save_content_profile_revision: { Args: { p_workspace_id: string; p_hub_id: string; p_profile_id: string; p_expected_revision: number; p_rules: Json }; Returns: number };
      set_content_profile_rule_enabled: { Args: { p_workspace_id: string; p_hub_id: string; p_profile_id: string; p_expected_revision: number; p_field: string; p_enabled: boolean }; Returns: number };
      set_content_profile_rule_mandatory: { Args: { p_workspace_id: string; p_hub_id: string; p_profile_id: string; p_expected_revision: number; p_field: string; p_mandatory: boolean }; Returns: number };
      set_hub_editorial_disabled: { Args: { p_workspace_id: string; p_hub_id: string; p_expected_revision: number; p_disabled: boolean }; Returns: number };
      restore_content_profile_defaults: { Args: { p_workspace_id: string; p_hub_id: string; p_profile_id: string; p_expected_revision: number }; Returns: number };
      set_content_profile_status: { Args: { p_workspace_id: string; p_hub_id: string; p_profile_id: string; p_status: "active" | "archived" }; Returns: undefined };
      assign_channel_brand: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string; p_brand_key: string | null }; Returns: undefined };
      get_channel_profile_ancestors: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string };
        Returns: { scope: "hub" | "platform" | "brand" | "channel"; profile_id: string; revision: number; rules_hash: string; rules: Json; platform: string; brand_key: string | null }[] };
      create_content_profile_snapshot: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_id: string; p_policy_version: string; p_policy_hash: string }; Returns: string };
      cp08_set_channel_automation: { Args: { p_channel_id: string; p_expected_version: number | null; p_config: Json }; Returns: Json };
      cp08_set_channel_automation_bulk: { Args: { p_items: Json }; Returns: Json };
      cp08_effective_stop: { Args: { p_channel_id: string }; Returns: Json };
      cp08_list_channel_page: { Args: { p_workspace_id: string; p_hub_id: string; p_page: number; p_q?: string | null; p_platform?: string | null; p_status?: string | null; p_health?: string | null; p_mode?: string | null; p_group_id?: string | null; p_parent_stop?: string | null }; Returns: { id: string; name: string; platform: "telegram" | "discord" | "facebook"; status: "active" | "archived"; enabled: boolean; credential_status: "none" | "active" | "revoked" }[] };
      cp09_delivery_analytics: { Args: { p_workspace_id: string; p_hub_id: string; p_from: string; p_to: string; p_platform?: "telegram" | "discord" | "facebook" | null; p_channel_id?: string | null; p_page?: number }; Returns: Json };
      cp08_read_effective_state: { Args: { p_workspace_id: string; p_hub_id: string; p_channel_ids: string[] }; Returns: Json };
      cp08_approve: { Args: { p_approval_id: string; p_revision: number; p_channel_id: string; p_snapshot_id: string; p_content_sha256: string }; Returns: Json };
      cp08_reject_approval: { Args: { p_approval_id: string }; Returns: Json };
      cp08_approve_bulk: { Args: { p_items: Json }; Returns: Json };
      cp08_set_stop: { Args: { p_scope_kind: string; p_scope_id: string; p_expected_version: number; p_reason_code?: string | null }; Returns: Json };
      cp08_clear_stop: { Args: { p_scope_kind: string; p_scope_id: string; p_expected_version: number }; Returns: Json };
      hub_access_role: { Args: { p_workspace_id: string; p_hub_id: string }; Returns: string | null };
      create_hub: {
        Args: { p_workspace_id: string; p_name: string; p_slug: string; p_description?: string | null };
        Returns: string;
      };
      update_hub: {
        Args: { p_workspace_id: string; p_hub_id: string; p_name: string; p_description?: string | null };
        Returns: undefined;
      };
      archive_hub: {
        Args: { p_workspace_id: string; p_hub_id: string };
        Returns: undefined;
      };
      update_content_post: {
        Args: {
          p_post_id: string;
          p_expected_version: number;
          p_title: string;
          p_body: string;
          p_status: Exclude<ContentPostStatus, "published">;
          p_scheduled_for: string | null;
          p_change_source?: ContentChangeSource;
        };
        Returns: ContentPostRow;
      };
      archive_content_post: {
        Args: { p_post_id: string; p_expected_version: number; p_change_source?: ContentChangeSource };
        Returns: ContentPostRow;
      };
      restore_content_post: {
        Args: { p_post_id: string; p_expected_version: number; p_change_source?: ContentChangeSource };
        Returns: ContentPostRow;
      };
      request_post_publish: {
        Args: {
          p_post_id: string;
          p_expected_version: number;
          p_source?: ContentChangeSource;
          p_agent_turn_id?: string | null;
          p_reason?: string | null;
          /** M4.6a. Omitted (legacy user calls): the workspace's internal destination. Required for agent requests. */
          p_destination_id?: string | null;
        };
        Returns: ContentPublishRequestRow;
      };
      approve_publish_request: {
        /** p_expected_destination_id (M4.6a): when given, must equal the request's destination. */
        Args: { p_request_id: string; p_expected_post_version: number; p_expected_destination_id?: string | null };
        Returns: ContentPostRow;
      };
      reject_publish_request: {
        Args: { p_request_id: string; p_note?: string | null };
        Returns: ContentPublishRequestRow;
      };
      shares_workspace_with: {
        Args: { p_user_id: string };
        Returns: boolean;
      };
      cancel_publish_request: {
        Args: { p_request_id: string };
        Returns: ContentPublishRequestRow;
      };
    };
    Enums: {
      workspace_role: WorkspaceRole;
      content_post_status: ContentPostStatus;
      content_change_source: ContentChangeSource;
      publish_request_status: PublishRequestStatus;
      publish_request_cancel_reason: PublishRequestCancelReason;
      publish_request_event: PublishRequestEvent;
    };
    CompositeTypes: { [_ in never]: never };
  };
};
