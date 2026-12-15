-- MANUAL rollback of 20261213090000_cp07_queue_schema.sql. Never auto-applied; disposable databases (or an Owner-approved rollback after a
-- backup export) only: it DESTROYS all CP07 queue data (jobs, attempts, DLQ, tombstones, audit). Order: run BEFORE the CP06 down scripts
-- (CP07 holds restrict FKs to cv_variants / cv_variant_revisions / cv_image_derivatives / cv_generation_batches / content_profile_snapshots),
-- so while CP07 rows or tables exist a CP06 down script is blocked by those FKs. Reuses (does not drop) contentpilot_private.refuse_change().
begin;
drop function if exists public.set_pq_hub_enabled(uuid, uuid, boolean);
drop function if exists contentpilot_private.pq_assert_enabled(uuid, uuid);
drop function if exists contentpilot_private.pq_send_authorization(uuid);
drop function if exists contentpilot_private.pq_release_authorization(uuid);
drop table if exists contentpilot_private.pq_attempt_fences;
drop table if exists contentpilot_private.pq_leases;
drop table if exists public.pq_dead_letters;
drop table if exists public.pq_delivery_attempts;
drop table if exists public.pq_deliveries;
drop table if exists public.pq_generation_jobs;
drop table if exists contentpilot_private.pq_dedup_tombstones;
drop table if exists contentpilot_private.pq_fair_state;
drop table if exists contentpilot_private.pq_rate_buckets;
drop function if exists contentpilot_private.can_run_delivery_worker(uuid);
drop function if exists contentpilot_private.can_run_generation_worker(uuid);
drop table if exists contentpilot_private.pq_delivery_workers;
drop table if exists contentpilot_private.pq_generation_workers;
drop table if exists contentpilot_private.pq_config;
drop table if exists contentpilot_private.pq_audit_log;
drop table if exists contentpilot_private.pq_hub_settings;
drop function if exists contentpilot_private.pq_deliveries_guard();
drop function if exists contentpilot_private.pq_generation_jobs_guard();
drop function if exists contentpilot_private.pq_attempts_guard();
drop function if exists contentpilot_private.pq_leases_guard();
drop function if exists contentpilot_private.pq_worker_registry_guard();
drop function if exists contentpilot_private.pq_config_guard();
drop function if exists contentpilot_private.pq_delivery_edge_ok(text, text);
drop function if exists contentpilot_private.pq_job_edge_ok(text, text);
drop function if exists contentpilot_private.pq_config_cap(text);
commit;
