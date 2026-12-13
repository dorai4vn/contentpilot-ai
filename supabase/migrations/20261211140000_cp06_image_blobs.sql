-- CP06 step 3b: durable image bytes (design D-7: pg bytea, originals <= 2 000 000 B, derivatives <= 512 KiB) with DB-side verification.
-- The DB recomputes sha256 and length from the stored bytes and derives MIME + dimensions from the file header; a trigger refuses any
-- asset/derivative row whose metadata does not equal its blob. Header-level validation only (no full decode): a decode/re-encode in the
-- TS worker stays a pre-activation gate. Additive; engine-role write, HUB-viewer read through a scoped function; no service-role.
-- Rollback: supabase/rollback/20261211140000_cp06_image_blobs_down.sql
begin;

create function contentpilot_private.cp06_image_header(p_data bytea) returns table (mime text, width integer, height integer)
language plpgsql immutable set search_path = '' as $$
declare n integer := octet_length(p_data); i integer; m integer; l integer; k integer := 0; b0 integer; b1 integer; b2 integer; b3 integer; b4 integer;
begin
  if n < 32 then raise exception 'invalid_image' using errcode = 'CP604'; end if;
  if substring(p_data from 1 for 8) = '\x89504e470d0a1a0a'::bytea and substring(p_data from 13 for 4) = '\x49484452'::bytea then
    mime := 'image/png';
    width := get_byte(p_data, 16) * 16777216 + get_byte(p_data, 17) * 65536 + get_byte(p_data, 18) * 256 + get_byte(p_data, 19);
    height := get_byte(p_data, 20) * 16777216 + get_byte(p_data, 21) * 65536 + get_byte(p_data, 22) * 256 + get_byte(p_data, 23);
    return next; return;
  elsif substring(p_data from 1 for 3) = '\xffd8ff'::bytea then
    mime := 'image/jpeg'; i := 2;
    while i + 9 < n and k < 64 loop
      k := k + 1;
      if get_byte(p_data, i) <> 255 then raise exception 'invalid_image' using errcode = 'CP604'; end if;
      m := get_byte(p_data, i + 1);
      if m = 255 then i := i + 1; continue; end if;
      if m between 192 and 207 and m not in (196, 200, 204) then
        height := get_byte(p_data, i + 5) * 256 + get_byte(p_data, i + 6);
        width := get_byte(p_data, i + 7) * 256 + get_byte(p_data, i + 8);
        return next; return;
      end if;
      if m = 218 then raise exception 'invalid_image' using errcode = 'CP604'; end if; -- scan data before any frame header
      if m = 216 or m = 1 or m between 208 and 215 then i := i + 2; continue; end if;
      l := get_byte(p_data, i + 2) * 256 + get_byte(p_data, i + 3);
      if l < 2 then raise exception 'invalid_image' using errcode = 'CP604'; end if;
      i := i + 2 + l;
    end loop;
    raise exception 'invalid_image' using errcode = 'CP604';
  elsif substring(p_data from 1 for 4) = '\x52494646'::bytea and substring(p_data from 9 for 4) = '\x57454250'::bytea then
    mime := 'image/webp';
    if substring(p_data from 13 for 4) = '\x56503858'::bytea then -- VP8X
      width := 1 + get_byte(p_data, 24) + get_byte(p_data, 25) * 256 + get_byte(p_data, 26) * 65536;
      height := 1 + get_byte(p_data, 27) + get_byte(p_data, 28) * 256 + get_byte(p_data, 29) * 65536;
    elsif substring(p_data from 13 for 4) = '\x56503820'::bytea and substring(p_data from 24 for 3) = '\x9d012a'::bytea then -- VP8 (lossy)
      width := (get_byte(p_data, 26) + get_byte(p_data, 27) * 256) & 16383;
      height := (get_byte(p_data, 28) + get_byte(p_data, 29) * 256) & 16383;
    elsif substring(p_data from 13 for 4) = '\x5650384c'::bytea and get_byte(p_data, 20) = 47 then -- VP8L (lossless)
      b1 := get_byte(p_data, 21); b2 := get_byte(p_data, 22); b3 := get_byte(p_data, 23); b4 := get_byte(p_data, 24);
      width := 1 + (b1 | ((b2 & 63) << 8));
      height := 1 + ((b2 >> 6) | (b3 << 2) | ((b4 & 15) << 10));
    else raise exception 'invalid_image' using errcode = 'CP604'; end if;
    return next; return;
  end if;
  raise exception 'invalid_image' using errcode = 'CP604';
end $$;

create table public.cv_image_blobs (
  workspace_id uuid not null,
  hub_id       uuid not null,
  sha256       text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  kind         text not null check (kind in ('original', 'derivative')),
  mime         text not null check (mime in ('image/jpeg', 'image/png', 'image/webp')),
  width        integer not null check (width between 1 and 8000),
  height       integer not null check (height between 1 and 8000),
  bytes        integer not null check (bytes between 1 and 2000000),
  data         bytea not null,
  created_at   timestamptz not null default now(),
  primary key (workspace_id, sha256),
  constraint cv_image_blobs_hash check (sha256 = encode(pg_catalog.sha256(data), 'hex')),
  constraint cv_image_blobs_len check (bytes = octet_length(data)),
  constraint cv_image_blobs_original check (kind <> 'original' or (width between 400 and 8000 and height between 400 and 8000 and width::bigint * height <= 40000000)),
  constraint cv_image_blobs_derivative check (kind <> 'derivative' or (mime = 'image/jpeg' and bytes <= 524288 and width <= 1280 and height <= 1280))
);

-- MIME / width / height are DERIVED from the bytes, never taken from the caller.
create function contentpilot_private.cp06_blob_derive() returns trigger language plpgsql set search_path = '' as $$
declare h record;
begin
  select * into h from contentpilot_private.cp06_image_header(new.data);
  new.mime := h.mime; new.width := h.width; new.height := h.height; new.bytes := octet_length(new.data);
  new.sha256 := encode(pg_catalog.sha256(new.data), 'hex');
  return new;
end $$;
create trigger cv_image_blobs_derive before insert on public.cv_image_blobs for each row execute function contentpilot_private.cp06_blob_derive();
create trigger cv_image_blobs_immutable before update or delete on public.cv_image_blobs for each row execute function contentpilot_private.refuse_change();
create trigger cv_image_blobs_no_truncate before truncate on public.cv_image_blobs for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_image_blobs enable row level security;
revoke all on table public.cv_image_blobs from public, anon, authenticated, service_role; -- bytes are only reachable through get_image_blob

-- An asset/derivative row is valid only if durable bytes with identical hash, MIME, dimensions and length exist in its own workspace/HUB.
create function contentpilot_private.cp06_require_blob() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_kind text := case tg_table_name when 'cv_image_assets' then 'original' else 'derivative' end;
begin
  if new.blob_ref is distinct from 'pg:' || new.sha256 or not exists (
    select 1 from public.cv_image_blobs b
     where (b.workspace_id, b.hub_id, b.sha256, b.kind, b.mime, b.width, b.height, b.bytes) = (new.workspace_id, new.hub_id, new.sha256, v_kind, new.mime, new.width, new.height, new.bytes)) then
    raise exception 'image_blob_mismatch' using errcode = 'CP604';
  end if;
  return new;
end $$;
create trigger cv_image_assets_blob before insert on public.cv_image_assets for each row execute function contentpilot_private.cp06_require_blob();
create trigger cv_image_derivatives_blob before insert on public.cv_image_derivatives for each row execute function contentpilot_private.cp06_require_blob();

-- N (engine only). Stores verified bytes; returns the DB-derived facts the caller must pass to record_*. Same bytes = idempotent.
create function public.store_image_blob(p_workspace_id uuid, p_hub_id uuid, p_kind text, p_data bytea) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v public.cv_image_blobs; v_sha text; v_cap integer := case p_kind when 'original' then 2000000 else 524288 end;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_data is null or p_kind not in ('original', 'derivative') or octet_length(p_data) > v_cap then
    raise exception 'invalid_image' using errcode = 'CP604';
  end if;
  v_sha := encode(pg_catalog.sha256(p_data), 'hex');
  perform pg_advisory_xact_lock(hashtextextended('cv_img:' || p_workspace_id || ':' || v_sha, 0));
  select * into v from public.cv_image_blobs b where (b.workspace_id, b.sha256) = (p_workspace_id, v_sha);
  if found then
    if (v.hub_id, v.kind) is distinct from (p_hub_id, p_kind) then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
  else
    insert into public.cv_image_blobs (workspace_id, hub_id, sha256, kind, mime, width, height, bytes, data)
    values (p_workspace_id, p_hub_id, v_sha, p_kind, 'image/jpeg', 1, 1, 1, p_data) returning * into v; -- placeholders overwritten by the derive trigger
  end if;
  return jsonb_build_object('sha256', v.sha256, 'mime', v.mime, 'width', v.width, 'height', v.height, 'bytes', v.bytes, 'blob_ref', 'pg:' || v.sha256);
end $$;

-- Q (HUB viewer). Auth check first, then a HUB-scoped lookup of an asset/derivative hash; bytes of other HUBs/workspaces are never returned.
create function public.get_image_blob(p_workspace_id uuid, p_hub_id uuid, p_sha256 text) returns bytea
language plpgsql stable security definer set search_path = '' as $$
declare v bytea;
begin
  if not public.has_hub_access(p_workspace_id, p_hub_id, 'viewer') then raise exception 'Not found' using errcode = 'CP404'; end if;
  select b.data into v from public.cv_image_blobs b
   where (b.workspace_id, b.hub_id, b.sha256) = (p_workspace_id, p_hub_id, p_sha256)
     and (exists (select 1 from public.cv_image_assets a where (a.workspace_id, a.hub_id, a.sha256) = (b.workspace_id, b.hub_id, b.sha256))
       or exists (select 1 from public.cv_image_derivatives d where (d.workspace_id, d.hub_id, d.sha256) = (b.workspace_id, b.hub_id, b.sha256)));
  if v is null then raise exception 'Not found' using errcode = 'CP404'; end if;
  return v;
end $$;

revoke all on function public.store_image_blob(uuid, uuid, text, bytea), public.get_image_blob(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.store_image_blob(uuid, uuid, text, bytea) to contentpilot_cp06_engine;
grant execute on function public.get_image_blob(uuid, uuid, text) to authenticated;
revoke all on function contentpilot_private.cp06_image_header(bytea), contentpilot_private.cp06_blob_derive(), contentpilot_private.cp06_require_blob() from public, anon, authenticated, service_role;
commit;
