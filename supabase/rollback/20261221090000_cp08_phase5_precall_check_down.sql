-- CP08 phase 5 (checkpoints A+B) down: drops the additive functions and restores the EXACT CP07 pq_delivery_edge_ok body (no table, no data changed). Run BEFORE the phase-4 down.
-- Deliveries that moved sending->held / held->reconciled_sent keep their rows (retained business data); the guard simply refuses any further such transition.
begin;
drop function public.pq_abort_before_call(uuid, uuid, bigint, text);
drop function public.cp08_precall_check(uuid, uuid, bigint);
drop function contentpilot_private.cp08_precall_gate(uuid);
drop function contentpilot_private.cp08_precall_identity(uuid, uuid, bigint);
create or replace function contentpilot_private.pq_delivery_edge_ok(p_from text, p_to text) returns boolean
language sql immutable set search_path = '' as $$
  select p_from = p_to or (p_from, p_to) in (
    ('held', 'queued'), ('held', 'cancelled'),
    ('queued', 'leased'), ('queued', 'held'), ('queued', 'cancelled'),
    ('leased', 'queued'), ('leased', 'held'), ('leased', 'sending'), ('leased', 'cancelled'),
    ('sending', 'sent'), ('sending', 'queued'), ('sending', 'dead'), ('sending', 'outcome_unknown'),
    ('outcome_unknown', 'reconciled_sent'), ('outcome_unknown', 'queued'), ('outcome_unknown', 'needs_manual'),
    ('needs_manual', 'reconciled_sent'), ('needs_manual', 'queued'), ('needs_manual', 'cancelled'),
    ('dead', 'queued'), ('dead', 'needs_manual'),
    -- late_report: any non-terminal state except held
    ('queued', 'reconciled_sent'), ('leased', 'reconciled_sent'), ('sending', 'reconciled_sent'), ('dead', 'reconciled_sent'))
$$;
commit;
