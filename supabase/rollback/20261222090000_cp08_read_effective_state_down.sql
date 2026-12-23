-- Down for 20261222090000_cp08_read_effective_state.sql: drops only the additive read function (no table/data/grant of any other object is touched).
begin;
drop function public.cp08_read_effective_state(uuid, uuid, uuid[]);
commit;
