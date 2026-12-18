-- CP08 phase 5 checkpoint A down: drops the two additive functions only (no table, no data, no other function was changed). Run BEFORE the phase-4 down.
begin;
drop function public.cp08_precall_check(uuid, uuid, bigint);
drop function contentpilot_private.cp08_precall_gate(uuid);
commit;
