-- CP06: trusted source ingestion (design §2.1/§2.2/§9). Additive; existing RPC signatures and applied migrations are untouched.
--  1. cv_source_sha256 / cv_claim_sha256: SQL twins of TS sourceContentSha256 / claimSha256 (canonicalJson over the closed Claim key set, JS key order,
--     JSON string escaping == PG to_json). Parity is pinned by fixtures in src/lib/variants/ingest.test.ts and tests/db/99o_cp06_trusted_ingestion.sql.
--  2. ingest_story_source (engine-only, class N, Off-gated): ONE transaction = story (create) or revision (append) + RSS pin + facts + evidence.
--     Hashes and fact ids are RECOMPUTED here; caller-supplied claim_sha256/fact_id are not accepted. Any failure rolls the whole ingestion back, so a
--     story can never be left with a revision but without its RSS pin/facts by this path. Retry = same payload => same ids; changed payload => CP602/CP603.
--  3. Evidence offsets are Unicode CODE POINTS in the DB (TS converts from UTF-16 at the boundary); the old astral-character rejection is removed.
-- Tracked (not solved here): the older separate RPCs (create_canonical_story / add_story_facts) remain engine-callable and do not recompute hashes;
-- D-13 (trusted runner role) still gates activation. TS validateEvidence runs in the TS caller before this RPC; the DB re-verifies span hashes only.
-- Rollback: supabase/rollback/20261211260000_cp06_trusted_ingestion_down.sql
begin;

create function contentpilot_private.cv_source_sha256(p_title text, p_summary text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to('{"summary":' || to_json(p_summary)::text || ',"title":' || to_json(p_title)::text || '}', 'UTF8')), 'hex')
$$;

-- NULL (never a hash) for anything that is not exactly a Claim: unknown keys, non-string/boolean values.
create function contentpilot_private.cv_claim_sha256(c jsonb) returns text
language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb; s text := ''; keys text[] := array['attributedTo','directed','modality','object','polarity','predicate','speaker','stage','subject','text','time','unit','value'];
begin
  if jsonb_typeof(c) is distinct from 'object' then return null; end if;
  if exists (select 1 from jsonb_object_keys(c) x where x <> all (keys)) then return null; end if;
  foreach k in array keys loop
    if c ? k then
      v := c -> k;
      if jsonb_typeof(v) = 'string' then s := s || case when s = '' then '' else ',' end || '"' || k || '":' || to_json(v #>> '{}')::text;
      elsif jsonb_typeof(v) = 'boolean' then s := s || case when s = '' then '' else ',' end || '"' || k || '":' || (v #>> '{}');
      else return null;
      end if;
    end if;
  end loop;
  return encode(sha256(convert_to('{' || s || '}', 'UTF8')), 'hex');
end $$;

-- offsets are code points now: no astral rejection
create or replace function contentpilot_private.cv_check_evidence() returns trigger language plpgsql set search_path = '' as $$
declare t text;
begin
  select case new.field when 'title' then r.title else r.summary end into t from public.cv_source_revisions r
   where (r.workspace_id, r.hub_id, r.story_id, r.revision) = (new.workspace_id, new.hub_id, new.story_id, new.source_revision);
  if t is null or new.span_end > char_length(t)
     or encode(sha256(convert_to(substr(t, new.span_start + 1, new.span_end - new.span_start), 'UTF8')), 'hex') <> new.span_sha256 then
    raise exception 'Invalid evidence span' using errcode = '22023';
  end if;
  return new;
end $$;

-- p_story_id NULL = create (revision 1, p_event_key/identity required); otherwise append a revision to that story (event_key etc. ignored).
-- p_facts: [{claim:{Claim}, evidence:[{field,start,end,span_sha256}]}] — evidence always refers to the revision ingested by THIS call.
create function public.ingest_story_source(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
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

revoke all on function contentpilot_private.cv_source_sha256(text, text), contentpilot_private.cv_claim_sha256(jsonb) from public, anon, authenticated, service_role;
revoke all on function public.ingest_story_source(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.ingest_story_source(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb) to contentpilot_cp06_engine;
commit;
