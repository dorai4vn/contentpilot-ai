-- CP06 stable settled-result replay: engine-only lookup of the STORED result of a settled batch by (claim token, raw response hash, usage).
-- Reads only immutable cv_batch_results, so it never depends on current QC code, profile/registry state or pinned inputs (no QC re-run, no model call).
-- Identity: exact response_hash + usage (provider_actual amount, or NULL <-> estimated_unknown). Unsettled batch => NULL (caller settles normally;
-- record_generation_result stays the single writer and still compares the DB-computed payload identity under the batch lock).
-- Rollback: supabase/rollback/20261212100000_cp06_result_replay_down.sql
begin;

create function public.get_settled_result(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid, p_usage bigint, p_response_hash text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare st public.cv_batch_state; prior public.cv_batch_results;
begin
  if p_claim_token is null or coalesce(p_response_hash, '') !~ '^[0-9a-f]{64}$' or (p_usage is not null and p_usage not between 0 and 1000000000000) then
    raise exception 'Invalid replay' using errcode = '22023';
  end if;
  if not exists (select 1 from public.cv_generation_batches x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_batch_id)) then
    raise exception 'Batch not found' using errcode = 'CP404';
  end if;
  select * into st from public.cv_batch_state s where s.batch_id = p_batch_id;
  if st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  select * into prior from public.cv_batch_results r where r.batch_id = p_batch_id;
  if not found then return null; end if;
  if prior.response_hash = p_response_hash
     and ((p_usage is null and prior.usage_source = 'estimated_unknown') or (p_usage is not null and prior.usage_source = 'provider_actual' and prior.usage_tokens = p_usage)) then
    return jsonb_build_object('result', 'settled', 'kind', prior.kind, 'revisions', prior.revisions, 'replayed', true);
  end if;
  raise exception 'response_conflict' using errcode = 'CP614';
end $$;
revoke all on function public.get_settled_result(uuid, uuid, uuid, uuid, bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.get_settled_result(uuid, uuid, uuid, uuid, bigint, text) to contentpilot_cp06_engine;

commit;
