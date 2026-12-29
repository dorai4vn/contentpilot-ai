-- F8 worker session (one of P parallel psql sessions): real RPCs only, typed errors recorded, MOCK only after allow. Needs :ws :worker
\set ON_ERROR_STOP on
\o /dev/null
create temp table c (d uuid primary key, tok uuid, fence bigint, bs text, pc text, mock integer not null default 0, fin text);
grant all on c to authenticated;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
create function pg_temp.f8_claim(p_ws uuid) returns void language plpgsql as $$
declare e jsonb;
begin
  for e in select * from jsonb_array_elements(public.pq_claim_deliveries(p_ws, 10)) loop
    insert into c (d, tok, fence) values ((e ->> 'delivery_id')::uuid, (e ->> 'lease_token')::uuid, (e ->> 'fence')::bigint)
      on conflict (d) do update set tok = excluded.tok, fence = excluded.fence, bs = null, pc = null;
  end loop;
exception when others then raise notice 'TYPED claim %', sqlstate;
end $$;
create function pg_temp.f8_begin(p_d uuid) returns void language plpgsql as $$
declare x c%rowtype;
begin select * into x from c where d = p_d; update c set bs = public.pq_begin_send(x.d, x.tok, x.fence) ->> 'result' where d = p_d;
exception when others then update c set bs = 'err:' || sqlstate where d = p_d; raise notice 'TYPED begin %', sqlstate;
end $$;
create function pg_temp.f8_pre(p_d uuid) returns void language plpgsql as $$
declare x c%rowtype;
begin select * into x from c where d = p_d; update c set pc = public.cp08_precall_check(x.d, x.tok, x.fence) where d = p_d;
exception when others then update c set pc = 'err:' || sqlstate where d = p_d; raise notice 'TYPED precall %', sqlstate;
end $$;
create function pg_temp.f8_mock(p_d uuid) returns void language plpgsql as $$
begin update c set mock = mock + 1 where d = p_d; raise notice 'MOCKED %', p_d; end $$;
create function pg_temp.f8_fin(p_d uuid) returns void language plpgsql as $$
declare x c%rowtype;
begin select * into x from c where d = p_d; update c set fin = public.pq_finish_delivery(x.d, x.tok, x.fence, 'sent', 'mock-f8', null) ->> 'state' where d = p_d;
exception when others then update c set fin = 'err:' || sqlstate where d = p_d; raise notice 'TYPED finish %', sqlstate;
end $$;
