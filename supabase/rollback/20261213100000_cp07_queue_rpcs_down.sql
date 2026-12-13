-- MANUAL rollback of 20261213100000_cp07_queue_rpcs.sql (phase 2 RPCs and the one added column pq_attempt_fences.worker_id). Never auto-applied. Run it BEFORE the phase-1 down
-- script (20261213090000_cp07_queue_schema_down.sql). Data written by the RPCs lives in the phase-1 tables and is removed by that script.
begin;
drop function if exists public.pq_reconcile_delivery(uuid, text, text);
drop function if exists contentpilot_private.pq_provider_idempotency_enforced(uuid);
drop function if exists contentpilot_private.pq_provider_absence_evidence(uuid);
drop function if exists public.pq_expire_generation(uuid);
drop function if exists public.pq_finish_generation(uuid, uuid, bigint, text);
drop function if exists public.pq_begin_generation(uuid, uuid, bigint);
drop function if exists public.pq_claim_generation(uuid, integer);
drop function if exists public.pq_enqueue_generation(uuid, uuid, uuid);
drop function if exists public.pq_cancel(uuid, text);
drop function if exists public.pq_finish_delivery(uuid, uuid, bigint, text, text, text, integer);
drop function if exists public.pq_begin_send(uuid, uuid, bigint);
drop function if exists public.pq_heartbeat(uuid, uuid, bigint);
drop function if exists public.pq_expire_leases(uuid);
drop function if exists public.pq_claim_deliveries(uuid, integer);
drop function if exists public.pq_enqueue_delivery(uuid, uuid, uuid, integer);
drop function if exists contentpilot_private.pq_drop_lease(uuid);
drop function if exists contentpilot_private.pq_expire_one(uuid);
drop function if exists contentpilot_private.pq_h1_reason(uuid, uuid, uuid, integer, uuid, uuid, text, integer);
drop function if exists contentpilot_private.pq_bucket_provision(uuid, uuid, text);
drop function if exists contentpilot_private.pq_cfg(uuid, text, integer);
alter table contentpilot_private.pq_attempt_fences drop column if exists worker_id;
commit;
