-- IPL (Image Pipeline Lite): accept the new "ipl-1.0" image-evidence policy alongside the legacy "fn11-a3e.1" policy and
-- add persistent, workspace-scoped exact-byte (SHA-256) image de-duplication to the attestation step.
--
-- ADDITIVE + transactional. NO backfill and NO rewrite of existing rows: legacy fn11-a3e.1 evidence keeps authorising
-- exactly what it authorised before (same exact-version / exact-bytes / workspace binding), evidence under any other policy
-- string (unknown, stale) still fails closed. Nothing is re-queued; old pending/approved posts are untouched.
--
-- WHAT CHANGES
--   1. contentpilot_private.image_policy_ok: accepts 'fn11-a3e.1' (legacy) and 'ipl-1.0'. Nothing else.
--   2. contentpilot_private.sports_image_skips.reason_code: + 'image_source_invalid', 'image_duplicate' (superset).
--   3. index sports_image_evidence_workspace_hash (workspace_id, image_sha256) for the duplicate lookup.
--   4. public.attest_sports_image (same signature/grants): for policy 'ipl-1.0' ONLY, serialises on (workspace, sha256)
--      with a transaction-scoped advisory lock and refuses (returns false + logs 'image_duplicate') when ANOTHER post of the
--      same workspace already holds evidence for the same exact bytes within the retention window.
--
-- DEDUP SEMANTICS
--   scope      : the workspace (tenants never see or block each other; the evidence row already carries workspace_id).
--   different  : only other posts (post_id <>). Same post/version re-attestation (retry) is idempotent; another version of the
--   posts only   same post may reuse the same bytes.
--   retention  : the holder's evidence must be < 30 days old (same horizon as the skip log) and the holder post must not be
--                archived (archiving the earlier post releases its image). Cancelled/failed deliveries and pending/approved
--                requests do NOT release it (the image was already chosen for that story); legacy fn11-a3e.1 evidence counts
--                as a holder (conservative) but legacy attestations are NOT themselves de-duplicated (rollback-compatible).
--   atomic     : pg_advisory_xact_lock(hash of workspace+sha256) is held until commit, and the existence check runs in a new
--                READ COMMITTED snapshot after the lock, so concurrent contenders are serialised: exactly one wins.
--   no effect  : a refused duplicate writes NO evidence (so it can never be claimed, auto-published or delivered; it stays a
--                draft in review) and never touches existing evidence.
--
-- ROLLBACK (schema): re-create image_policy_ok from 20261128220000 (only 'fn11-a3e.1'; ipl-1.0 evidence then stops authorising
-- sends = fail closed), re-create attest_sports_image from 20261128220000, drop index sports_image_evidence_workspace_hash,
-- delete skip rows with the two new reason codes and restore the original check constraint. Code rollback needs no schema
-- rollback: the previous app only attests 'fn11-a3e.1', which stays valid.
begin;

create or replace function contentpilot_private.image_policy_ok(p_policy text)
returns boolean language sql immutable set search_path = '' as $$ select p_policy in ('fn11-a3e.1', 'ipl-1.0') $$;

alter table contentpilot_private.sports_image_skips drop constraint sports_image_skips_reason_code_check;
alter table contentpilot_private.sports_image_skips add constraint sports_image_skips_reason_code_check
  check (reason_code in ('no_image','image_invalid','image_qc_rejected','image_evidence_missing',
    'image_model_unavailable','image_timeout','image_policy_stale','image_source_invalid','image_duplicate'));

create index sports_image_evidence_workspace_hash on contentpilot_private.sports_image_evidence (workspace_id, image_sha256);

create or replace function public.attest_sports_image(
  p_workspace_id uuid, p_post_id uuid, p_post_version integer, p_policy_version text, p_expected_sha256 bytea
) returns boolean language plpgsql security definer set search_path = '' as $$
declare h bytea; n public.sports_news_items;
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if p_policy_version is null or not contentpilot_private.image_policy_ok(p_policy_version) then
    raise exception 'Invalid policy version' using errcode = '22023';
  end if;
  if p_expected_sha256 is null or octet_length(p_expected_sha256) <> 32 or p_post_version is null or p_post_version < 1 then
    raise exception 'Invalid evidence' using errcode = '22023';
  end if;
  -- Lock the row holding the bytes: no concurrent writer can change them between recompute and evidence insert.
  select * into n from public.sports_news_items i where (i.post_id, i.workspace_id) = (p_post_id, p_workspace_id) for update;
  if not found then return false; end if;
  if not exists (select 1 from public.content_post_versions v where (v.post_id, v.version) = (p_post_id, p_post_version)) then
    return false;
  end if;
  if p_post_version > 1 then
    perform 1 from public.sports_news_revision_photos r where (r.post_id, r.post_version) = (p_post_id, p_post_version) for update;
  end if;
  h := contentpilot_private.rss_image_hash(p_post_id, p_post_version);
  if h is null or h <> p_expected_sha256 then return false; end if;

  if p_policy_version = 'ipl-1.0' then
    -- Serialise every contender for these exact bytes in this workspace until commit, then look for another post's evidence.
    perform pg_advisory_xact_lock(hashtextextended('ipl-image:' || p_workspace_id::text || ':' || encode(h, 'hex'), 0));
    if exists (
      select 1 from contentpilot_private.sports_image_evidence e
      join public.content_posts cp on cp.id = e.post_id
      where e.workspace_id = p_workspace_id and e.image_sha256 = h and e.post_id <> p_post_id
        and e.recorded_at > clock_timestamp() - interval '30 days'
        and cp.archived_at is null
    ) then
      perform contentpilot_private.log_image_skip(p_workspace_id, n.project_id, p_post_id, p_post_version, null, 'record', 'image_duplicate');
      return false;
    end if;
  end if;

  insert into contentpilot_private.sports_image_evidence(post_id, post_version, workspace_id, image_sha256, policy_version, recorded_by)
  values (p_post_id, p_post_version, p_workspace_id, h, p_policy_version, (select auth.uid()))
  on conflict (post_id, post_version) do update
    set image_sha256 = excluded.image_sha256, policy_version = excluded.policy_version,
        recorded_by = excluded.recorded_by, recorded_at = clock_timestamp()
    where contentpilot_private.sports_image_evidence.workspace_id = p_workspace_id;
  return true;
end $$;
revoke all on function public.attest_sports_image(uuid,uuid,integer,text,bytea) from public, anon, authenticated, service_role;
grant execute on function public.attest_sports_image(uuid,uuid,integer,text,bytea) to authenticated;

commit;
