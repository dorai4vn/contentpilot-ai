-- MANUAL rollback of 20261211270000_cp06_ingestion_gate.sql (disposable DB / Owner-approved only). Run BEFORE the 260000 down.
-- Restores the 260000 ingest_story_source body and the engine's direct EXECUTE on the four legacy RPCs; drops cv_ingestions (finalization rows are lost).
begin;
drop trigger if exists cv_selections_finalized on public.cv_selections;
drop function if exists contentpilot_private.cv_selection_requires_finalized();
create or replace function public.ingest_story_source(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
  p_follows_story_id uuid, p_source_url text, p_title text, p_summary text, p_rss_image_url text, p_facts jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_hash text; v_story uuid; v_rev integer; f jsonb; e jsonb; v_sha text; v_id text; v_ev jsonb; v_out jsonb := '[]'::jsonb; v_n integer;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if jsonb_typeof(p_facts) is distinct from 'array' or jsonb_array_length(p_facts) > 40 or p_title is null or p_summary is null then
    raise exception 'Invalid facts' using errcode = '22023';
  end if;
  v_hash := contentpilot_private.cv_source_sha256(p_title, p_summary);
  if p_story_id is null then
    v_story := public.create_canonical_story(p_workspace_id, p_hub_id, p_event_key, p_identity_version, p_identity_resolved, p_follows_story_id, p_source_url, p_title, p_summary, v_hash);
    v_rev := 1;
  else
    v_story := p_story_id;
    v_rev := public.append_source_revision(p_workspace_id, p_hub_id, p_story_id, p_source_url, p_title, p_summary, v_hash);
  end if;
  perform public.pin_source_rss_image(p_workspace_id, p_hub_id, v_story, v_rev, p_rss_image_url);
  for f in select * from jsonb_array_elements(p_facts) loop
    v_sha := contentpilot_private.cv_claim_sha256(f -> 'claim');
    if v_sha is null or jsonb_typeof(f -> 'evidence') is distinct from 'array' or jsonb_array_length(f -> 'evidence') not between 1 and 8 then
      raise exception 'Invalid facts' using errcode = '22023';
    end if;
    v_id := 'f_' || left(encode(sha256(convert_to(v_story::text || '|' || v_sha, 'UTF8')), 'hex'), 16);
    v_ev := '[]'::jsonb;
    for e in select * from jsonb_array_elements(f -> 'evidence') loop
      if jsonb_typeof(e) is distinct from 'object' or (e ->> 'field') not in ('title', 'summary') or (e ->> 'start') !~ '^[0-9]{1,6}$' or (e ->> 'end') !~ '^[0-9]{1,6}$'
         or (e ->> 'span_sha256') !~ '^[0-9a-f]{64}$' then
        raise exception 'Invalid facts' using errcode = '22023';
      end if;
      v_ev := v_ev || jsonb_build_object('source_revision', v_rev, 'field', e ->> 'field', 'start', (e ->> 'start')::integer, 'end', (e ->> 'end')::integer, 'span_sha256', e ->> 'span_sha256');
    end loop;
    v_out := v_out || jsonb_build_object('claim', f -> 'claim', 'fact_id', v_id, 'claim_sha256', v_sha, 'evidence', v_ev);
  end loop;
  v_n := public.add_story_facts(p_workspace_id, p_hub_id, v_story, v_out);
  return jsonb_build_object('story_id', v_story, 'revision', v_rev, 'source_sha256', v_hash, 'new_facts', v_n,
    'fact_ids', (select coalesce(jsonb_agg(x ->> 'fact_id'), '[]'::jsonb) from jsonb_array_elements(v_out) x));
end $$;

drop function if exists contentpilot_private.cv_claim_valid(jsonb);
drop table if exists public.cv_ingestions;
grant execute on function public.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text),
  public.append_source_revision(uuid, uuid, uuid, text, text, text, text), public.add_story_facts(uuid, uuid, uuid, jsonb),
  public.pin_source_rss_image(uuid, uuid, uuid, integer, text) to contentpilot_cp06_engine;
commit;
