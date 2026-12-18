-- CP08 phase 4 down: restores the exact CP07 DENY stubs of pq_send_authorization and pq_release_authorization, drops cp08_authorize, (STABLE sql, 'deny:cp08_not_installed') and the exact phase-1 cp08_detail_ok body.
-- No data is created by the up migration besides rows written by calling the hook (quota/approval/audit = retained business data, still valid for the phase 1-3 schema).
-- Refuses nothing: with the stub restored real send is DENY again. Run BEFORE the phase-3 down.
begin;
create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'deny:cp08_not_installed'::text $$;
create or replace function contentpilot_private.pq_release_authorization(p_delivery_id uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'deny:cp08_not_installed'::text $$;
drop function contentpilot_private.cp08_authorize(uuid, boolean);
create or replace function contentpilot_private.cp08_detail_ok(p_detail jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select jsonb_typeof(p_detail) = 'object' and pg_column_size(p_detail) <= 512 and not exists (
    select 1 from jsonb_each(p_detail) e
     where e.key not in ('code', 'scope', 'kind', 'mode', 'platform', 'from_state', 'to_state', 'count', 'version', 'ok')
        or not ((e.key in ('count', 'version') and jsonb_typeof(e.value) = 'number' and (e.value #>> '{}') ~ '^[0-9]{1,6}$')
             or (e.key = 'ok' and jsonb_typeof(e.value) = 'boolean')
             or (e.key not in ('count', 'version', 'ok') and jsonb_typeof(e.value) = 'string'
                 and (e.value #>> '{}') in ('hub', 'group', 'channel', 'project_day', 'telegram', 'discord', 'facebook', 'off', 'semi', 'auto',
                   'held', 'queued', 'leased', 'sending', 'sent', 'dead', 'cancelled', 'outcome_unknown', 'needs_manual',
                   'stop_set', 'stop_cleared', 'send_enabled', 'send_disabled', 'approved', 'rejected', 'revoked', 'consumed',
                   'quota_reserved', 'quota_released', 'quota_reinstated', 'late_success', 'denied'))))
$$;
commit;
