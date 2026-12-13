-- CP06: close the rights boundary at final QC / activation.
--  * host match is EXACT (an allowed CDN host must be listed explicitly; no implicit subdomains) - TS inAllowlist is aligned.
--  * record_differentiation_round refuses a 'pass' verdict (whole round, nothing written) and activate_variant_revision refuses activation (pointer untouched)
--    when the exact-revision image binding's cached asset is not authorized by the policy pinned to the selection's source revision (CP621).
-- Rollback: supabase/rollback/20261212140000_cp06_rights_final_gates_down.sql
begin;
create or replace function contentpilot_private.cp06_image_rights_reason(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_revision integer, p_url text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_rev integer := p_revision; p public.cv_source_rights_policies; v_host text;
begin
  if v_rev is null then
    select max(r.revision) into v_rev from public.cv_source_revisions r where (r.workspace_id, r.hub_id, r.story_id) = (p_workspace_id, p_hub_id, p_story_id);
  end if;
  select pol.* into p from public.cv_source_rights_pins pn join public.cv_source_rights_policies pol on pol.id = pn.policy_id
   where (pn.workspace_id, pn.hub_id, pn.story_id, pn.revision) = (p_workspace_id, p_hub_id, p_story_id, v_rev);
  if not found then return 'source_rights_not_pinned'; end if;
  if not p.reuse_authorized then return 'source_rights_denied'; end if;
  -- https only, no userinfo (the host class excludes '@'), optional port; EXACT host match only (no implicit subdomains: every CDN host must be listed in the policy)
  v_host := lower(substring(coalesce(p_url, '') from '^https://([^/:?#@\s]+)(?::[0-9]+)?(?:[/?#]|$)'));
  if v_host is null or not exists (select 1 from unnest(p.allowed_hosts) a where v_host = lower(a)) then
    return 'source_host_not_allowed';
  end if;
  return null;
end $$;
create function contentpilot_private.cp06_assert_binding_rights(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer) returns void
language plpgsql stable security definer set search_path = '' as $$
declare b public.cv_variant_asset_bindings; v_rev integer; v_url text;
begin
  select * into b from public.cv_variant_asset_bindings x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found then return; end if; -- a missing binding is refused by the caller's own binding check
  select max(ss.source_revision) into v_rev from public.cv_selection_sources ss where ss.selection_id = b.selection_id;
  select a.source_url into v_url from public.cv_image_assets a where (a.workspace_id, a.hub_id, a.story_id, a.id) = (b.workspace_id, b.hub_id, b.story_id, b.asset_id);
  perform contentpilot_private.cp06_assert_image_rights(b.workspace_id, b.hub_id, b.story_id, v_rev, v_url);
end $$;
revoke all on function contentpilot_private.cp06_assert_binding_rights(uuid, uuid, uuid, integer) from public, anon, authenticated, service_role;

create or replace function public.record_differentiation_round(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid, p_round integer, p_input_set_hash text, p_verdicts jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_sel public.cv_selections; v_vsha text; prior public.cv_differentiation_rounds; s record; v_res text; n_pass integer := 0; n_fail integer := 0; v_cur text;
begin
  if p_round is null or p_round < 1 or coalesce(p_input_set_hash, '') !~ '^[0-9a-f]{64}$' or jsonb_typeof(p_verdicts) is distinct from 'array' or jsonb_array_length(p_verdicts) > 500 then
    raise exception 'Invalid round' using errcode = '22023';
  end if;
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into v_sel from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || p_selection_id, 0));
  -- canonical verdict identity: sorted by channel, only the two meaningful keys
  if exists (select 1 from jsonb_array_elements(p_verdicts) e where jsonb_typeof(e) is distinct from 'object' or coalesce(e ->> 'result', '') not in ('pass', 'fail')
             or coalesce(e ->> 'channel_id', '') !~ '^[0-9a-f-]{36}$') then raise exception 'Invalid verdict' using errcode = '22023'; end if;
  select encode(sha256(convert_to(coalesce(string_agg((e ->> 'channel_id') || ':' || (e ->> 'result'), '|' order by (e ->> 'channel_id')), ''), 'UTF8')), 'hex') into v_vsha
    from jsonb_array_elements(p_verdicts) e;
  select * into prior from public.cv_differentiation_rounds x where (x.selection_id, x.round) = (p_selection_id, p_round);
  if found then
    if (prior.input_set_hash, prior.verdicts_sha256) = (p_input_set_hash, v_vsha) then return jsonb_build_object('result', 'recorded', 'round', p_round, 'replayed', true); end if;
    raise exception 'round_conflict' using errcode = 'CP614';
  end if;
  if p_round <> coalesce((select max(x.round) from public.cv_differentiation_rounds x where x.selection_id = p_selection_id), 0) + 1 then
    raise exception 'Round out of order' using errcode = 'CP617';
  end if;
  v_cur := contentpilot_private.cv_diff_set_hash(p_selection_id);
  if v_cur is distinct from p_input_set_hash then raise exception 'stale_round' using errcode = 'CP617'; end if;
  -- not ready while a batch of this selection is outstanding or a channel is still non-terminal (ambiguous batches are excluded, not waited for)
  if exists (select 1 from public.cv_batch_channels bc join public.cv_batch_state st on st.batch_id = bc.batch_id
              where bc.selection_id = p_selection_id and st.status in ('planned', 'reserved', 'sent'))
     or exists (select 1 from public.cv_selection_channels sc
                 left join lateral (select x.* from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (sc.selection_id, sc.channel_id) order by x.seq desc limit 1) o on true
                where sc.selection_id = p_selection_id
                  and (o.outcome is null or o.outcome = 'candidate'   -- no outcome yet = not terminal (was a NULL-logic accident)
                       or contentpilot_private.cv_retry_eligible(p_selection_id, sc.channel_id, false))) then  -- retry/regenerate still possible: no premature round
    raise exception 'selection_not_ready' using errcode = 'CP620';
  end if;
  -- verdicts cover exactly the set: no missing, no extra, no duplicate channel
  if (select count(*) from contentpilot_private.cv_diff_set(p_selection_id)) <> jsonb_array_length(p_verdicts)
     or (select count(distinct e ->> 'channel_id') from jsonb_array_elements(p_verdicts) e) <> jsonb_array_length(p_verdicts)
     or exists (select 1 from jsonb_array_elements(p_verdicts) e where not exists (select 1 from contentpilot_private.cv_diff_set(p_selection_id) d where d.channel_id::text = e ->> 'channel_id')) then
    raise exception 'Verdicts do not match the set' using errcode = '22023';
  end if;
  -- a pass needs the exact-revision image binding and no failing QC row; otherwise the WHOLE round is refused (nothing written; bind, then retry)
  for s in select d.*, e ->> 'result' as result from contentpilot_private.cv_diff_set(p_selection_id) d join jsonb_array_elements(p_verdicts) e on e ->> 'channel_id' = d.channel_id::text loop
    if s.result = 'pass' then perform contentpilot_private.cp06_assert_binding_rights(p_workspace_id, p_hub_id, s.variant_id, s.revision); end if; -- rights BEFORE the binding check: unauthorized => CP621, nothing written
    if s.result = 'pass' and (not exists (select 1 from public.cv_variant_asset_bindings b where (b.variant_id, b.revision) = (s.variant_id, s.revision))
        or exists (select 1 from public.cv_variant_qc_results q where (q.variant_id, q.revision) = (s.variant_id, s.revision) and q.result = 'fail')) then
      raise exception 'qc_pass requires image binding and all QC rules passing' using errcode = 'CP618';
    end if;
  end loop;
  insert into public.cv_differentiation_rounds (workspace_id, hub_id, selection_id, round, input_set_hash, verdicts_sha256) values (p_workspace_id, p_hub_id, p_selection_id, p_round, p_input_set_hash, v_vsha);
  for s in select d.*, e ->> 'result' as result from contentpilot_private.cv_diff_set(p_selection_id) d join jsonb_array_elements(p_verdicts) e on e ->> 'channel_id' = d.channel_id::text order by d.channel_id loop
    insert into public.cv_differentiation_verdicts (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, result)
    values (p_workspace_id, p_hub_id, p_selection_id, p_round, s.channel_id, s.story_id, s.variant_id, s.revision, s.result);
    perform contentpilot_private.cv_add_outcome(p_workspace_id, p_hub_id, p_selection_id, s.channel_id, s.story_id, case s.result when 'pass' then 'qc_pass' else 'qc_fail' end,
      case s.result when 'pass' then null else 'insufficient_differentiation' end, s.variant_id, s.revision);
    -- §4.4 active regression: a revision that is the ACTIVE pointer now fails this round. Warn the manager (durable, immutable); never touch the pointer or publish.
    if s.result = 'fail' and exists (select 1 from public.cv_variants av where av.id = s.variant_id and av.active_revision = s.revision) then
      insert into public.cv_regression_warnings (workspace_id, hub_id, selection_id, round, channel_id, story_id, variant_id, revision, input_set_hash, warning)
      values (p_workspace_id, p_hub_id, p_selection_id, p_round, s.channel_id, s.story_id, s.variant_id, s.revision, p_input_set_hash, 'differentiation_regression');
      insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (p_workspace_id, p_hub_id, null, 'differentiation_regression', jsonb_build_object('selection_id', p_selection_id, 'round', p_round, 'channel_id', s.channel_id, 'variant_id', s.variant_id, 'revision', s.revision, 'input_set_hash', p_input_set_hash));
    end if;
    if s.result = 'pass' then n_pass := n_pass + 1; else n_fail := n_fail + 1; end if;
  end loop;
  return jsonb_build_object('result', 'recorded', 'round', p_round, 'replayed', false, 'passed', n_pass, 'failed', n_fail);
end $$;
create or replace function public.activate_variant_revision(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer, p_expected_seq bigint) returns bigint
language plpgsql security definer set search_path = '' as $$
declare r public.cv_variant_revisions; o public.cv_channel_outcomes; v_round integer;
begin
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found then raise exception 'Revision not found' using errcode = 'CP404'; end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || r.selection_id, 0));
  select * into o from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (r.selection_id, r.channel_id) order by x.seq desc limit 1;
  if o.outcome is distinct from 'qc_pass' or (o.variant_id, o.revision) is distinct from (p_variant_id, p_revision) then raise exception 'Revision is not qc_pass' using errcode = 'CP619'; end if;
  if not exists (select 1 from public.cv_variant_asset_bindings b where (b.variant_id, b.revision) = (p_variant_id, p_revision)) then raise exception 'Image binding missing' using errcode = 'CP619'; end if;
  perform contentpilot_private.cp06_assert_binding_rights(p_workspace_id, p_hub_id, p_variant_id, p_revision); -- the bound image must still be inside the pinned policy (pointer untouched on refusal)
  select max(rd.round) into v_round from public.cv_differentiation_rounds rd
   where rd.selection_id = r.selection_id and rd.input_set_hash = contentpilot_private.cv_diff_set_hash(r.selection_id)
     and exists (select 1 from public.cv_differentiation_verdicts v where (v.selection_id, v.round, v.channel_id, v.variant_id, v.revision) = (rd.selection_id, rd.round, r.channel_id, p_variant_id, p_revision) and v.result = 'pass');
  if v_round is null then raise exception 'No current differentiation pass' using errcode = 'CP619'; end if;
  return contentpilot_private.cv_set_active_revision(p_variant_id, p_expected_seq, p_revision);
end $$;
commit;
