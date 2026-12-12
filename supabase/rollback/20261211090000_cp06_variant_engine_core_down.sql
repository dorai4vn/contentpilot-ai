-- MANUAL rollback of 20261211090000_cp06_variant_engine_core.sql. Never auto-applied; disposable databases (or an Owner-approved rollback after a
-- backup export) only: it DESTROYS all CP06 data. Run BEFORE the CP05 down script (CP06 reuses contentpilot_private.refuse_change()).
-- The NOLOGIN role contentpilot_cp06_engine is cluster-global and is deliberately NOT dropped (it may be referenced from other databases);
-- its usage grant on schema public is revoked. Drops the one CP05 constraint added by CP06.
begin;
drop function if exists public.deactivate_variant_revision(uuid, uuid, uuid, bigint);
drop function if exists public.add_story_facts(uuid, uuid, uuid, jsonb);
drop function if exists public.append_source_revision(uuid, uuid, uuid, text, text, text, text);
drop function if exists public.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text);
drop function if exists public.set_cp06_hub_enabled(uuid, uuid, boolean);
alter table public.cv_variants drop constraint if exists cv_variants_active_fkey;
drop table if exists public.cv_variant_qc_results;
drop table if exists public.cv_channel_outcomes;
drop table if exists public.cv_variant_revision_facts;
drop table if exists public.cv_variant_revisions;
drop table if exists public.cv_variants;
drop table if exists public.cv_selection_channels;
drop table if exists public.cv_selection_facts;
drop table if exists public.cv_selection_sources;
drop table if exists public.cv_selections;
drop table if exists public.cv_fact_evidence;
drop table if exists public.cv_facts;
drop table if exists public.cv_source_revisions;
drop table if exists public.cv_stories;
drop table if exists contentpilot_private.cv_audit_log;
drop table if exists contentpilot_private.cp06_hub_settings;
drop function if exists contentpilot_private.cv_variants_guard();
drop function if exists contentpilot_private.cv_check_selection_fact();
drop function if exists contentpilot_private.cv_check_evidence();
drop function if exists contentpilot_private.cv_set_active_revision(uuid, bigint, integer);
drop function if exists contentpilot_private.cp06_assert_enabled(uuid, uuid);
alter table public.content_profile_snapshots drop constraint if exists content_profile_snapshots_hub_channel_platform_key;
revoke usage on schema public from contentpilot_cp06_engine;
commit;
