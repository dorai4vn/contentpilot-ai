-- MANUAL rollback of 20261210090000_cp05_content_profiles.sql. Never auto-applied; disposable databases only (production rollback is
-- app-only: profiles are configuration, nothing reads them yet). Drops every CP05 object and the CP05 unique constraint on social_channels.
-- Audit rows already written to hub_audit_events are generic CP04 rows and are kept.
begin;
drop function if exists public.create_content_profile_snapshot(uuid, uuid, uuid, text, text);
drop function if exists public.get_channel_profile_ancestors(uuid, uuid, uuid);
drop function if exists public.assign_channel_brand(uuid, uuid, uuid, text);
drop function if exists public.set_content_profile_status(uuid, uuid, uuid, text);
drop function if exists public.restore_content_profile_defaults(uuid, uuid, uuid, integer);
drop function if exists public.set_hub_editorial_disabled(uuid, uuid, integer, boolean);
drop function if exists public.set_content_profile_rule_mandatory(uuid, uuid, uuid, integer, text, boolean);
drop function if exists public.set_content_profile_rule_enabled(uuid, uuid, uuid, integer, text, boolean);
drop function if exists public.save_content_profile_revision(uuid, uuid, uuid, integer, jsonb);
drop function if exists public.create_content_profile(uuid, uuid, text, text, text, uuid, text, boolean);
drop table if exists public.content_profile_snapshots;
drop table if exists public.content_profile_revisions;
drop table if exists public.content_profiles;
drop table if exists public.channel_brand_assignments;
drop table if exists public.content_policy_versions;
drop function if exists contentpilot_private.channel_profile_ancestors(uuid, uuid, uuid);
drop function if exists contentpilot_private.profile_has_owner_controls(uuid);
drop function if exists contentpilot_private.append_profile_revision(uuid, jsonb, text);
drop function if exists contentpilot_private.default_profile_rules(text, text);
drop function if exists contentpilot_private.assert_ordinary_edit(jsonb, jsonb);
drop function if exists contentpilot_private.normalize_profile_rules(jsonb, text);
drop function if exists contentpilot_private.sha256_hex(text);
drop function if exists contentpilot_private.refuse_change();
alter table public.social_channels drop constraint if exists social_channels_hub_id_platform_key;
commit;
