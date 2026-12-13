-- CP06 step 3d: atomic store+record for originals and derivatives (design §6.4 / D-7). One transaction: the bytes and the row that references
-- them commit together or not at all, so a predictable conflict (second original for the story, cross-story reuse, bad scope) leaves NO orphan blob.
-- Thin engine-only wrappers over store_image_blob + record_story_image / record_image_derivative: the DB still derives sha256/MIME/size/dimensions
-- from the bytes. Lock order is fixed here as story -> (workspace, sha256) (the inner functions re-take the same locks reentrantly).
-- Additive. Rollback: supabase/rollback/20261211160000_cp06_image_store_record_down.sql
begin;
create function public.store_and_record_story_image(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_source_kind text, p_source_url text, p_retrieved_at timestamptz,
  p_rights_evidence jsonb, p_relevance_evidence jsonb, p_data bytea, p_policy_version text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare b jsonb; v_id uuid;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  b := public.store_image_blob(p_workspace_id, p_hub_id, 'original', p_data);
  v_id := public.record_story_image(p_workspace_id, p_hub_id, p_story_id, p_source_kind, p_source_url, p_retrieved_at, p_rights_evidence, p_relevance_evidence,
    b->>'sha256', b->>'mime', (b->>'width')::integer, (b->>'height')::integer, (b->>'bytes')::integer, b->>'blob_ref', p_policy_version);
  return b || jsonb_build_object('asset_id', v_id);
end $$;
create function public.store_and_record_image_derivative(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_asset_id uuid, p_spec_key text, p_derivation_key text, p_data bytea)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare b jsonb; v_id uuid;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  b := public.store_image_blob(p_workspace_id, p_hub_id, 'derivative', p_data); -- bytes equal to the original are refused here (blob kind conflict)
  v_id := public.record_image_derivative(p_workspace_id, p_hub_id, p_story_id, p_asset_id, p_spec_key, p_derivation_key,
    b->>'sha256', (b->>'width')::integer, (b->>'height')::integer, (b->>'bytes')::integer, b->>'blob_ref');
  return b || jsonb_build_object('derivative_id', v_id);
end $$;
revoke all on function public.store_and_record_story_image(uuid, uuid, uuid, text, text, timestamptz, jsonb, jsonb, bytea, text),
  public.store_and_record_image_derivative(uuid, uuid, uuid, uuid, text, text, bytea) from public, anon, authenticated, service_role;
grant execute on function public.store_and_record_story_image(uuid, uuid, uuid, text, text, timestamptz, jsonb, jsonb, bytea, text),
  public.store_and_record_image_derivative(uuid, uuid, uuid, uuid, text, text, bytea) to contentpilot_cp06_engine;
commit;
