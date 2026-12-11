-- MANUAL rollback of 20261211260000_cp06_trusted_ingestion.sql (disposable DB / Owner-approved only). Run FIRST.
-- Restores the original cv_check_evidence (astral characters rejected, offsets were UTF-16 == code points for BMP text only). Evidence rows that cite
-- astral-text sources written after the up migration would no longer re-verify under the old trigger; they are not modified here.
begin;
drop function if exists public.ingest_story_source(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb);
drop function if exists contentpilot_private.cv_claim_sha256(jsonb);
drop function if exists contentpilot_private.cv_source_sha256(text, text);
create or replace function contentpilot_private.cv_check_evidence() returns trigger language plpgsql set search_path = '' as $$
declare t text;
begin
  select case new.field when 'title' then r.title else r.summary end into t from public.cv_source_revisions r
   where (r.workspace_id, r.hub_id, r.story_id, r.revision) = (new.workspace_id, new.hub_id, new.story_id, new.source_revision);
  if t is null or t ~ E'[\\U00010000-\\U0010FFFF]' or new.span_end > char_length(t)
     or encode(sha256(convert_to(substr(t, new.span_start + 1, new.span_end - new.span_start), 'UTF8')), 'hex') <> new.span_sha256 then
    raise exception 'Invalid evidence span' using errcode = '22023';
  end if;
  return new;
end $$;
commit;
