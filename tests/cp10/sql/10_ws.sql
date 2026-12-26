-- Setup-only DML (S0, fresh c10 namespace, precedent 99u/99v/99zf/99zl). Needs :ws :owner :mgr :worker :stranger :idx
reset role;
insert into contentpilot_private.cv_qc_rules (qc_code_version, rule_id, mandatory) values ('qc-1', 'facts', true) on conflict do nothing;
insert into auth.users (id, email) select u::uuid, 'c10d-' || :'idx' || '-' || n || '@example.test' from (values (:'owner', 1), (:'mgr', 2), (:'worker', 3), (:'stranger', 4)) v(u, n);
insert into public.workspaces (id, name, created_by) values (:'ws', 'CP10 stage D WS ' || :'idx', :'owner');
insert into public.workspace_members (workspace_id, user_id, role) values (:'ws', :'mgr', 'admin'), (:'ws', :'worker', 'member');
insert into contentpilot_private.pq_delivery_workers (workspace_id, user_id) values (:'ws', :'worker');
-- S5 pq_config: lease long enough for one wave of sends (hard cap 120)
insert into contentpilot_private.pq_config (workspace_id, key, value) values (:'ws', 'lease_leased_s', 120) on conflict (workspace_id, key) do update set value = excluded.value;
