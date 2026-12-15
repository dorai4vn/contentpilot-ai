-- CP07 per-channel fixture driver (psql -v n=<unique> -v chx=<channel id> -v hubc=<hub id>): one more fully valid story + active variant through the real CP06 surface.
-- Needs ws/owner/mgr/pv/ph below; the HUB must already have the CP06 gates, config, budget and qc rule (see the includer).
\set ON_ERROR_STOP on
set client_min_messages = warning;
\ir cp07_helpers.sql
\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set pv 'cp05-2026-12-08'
\set ph '40b3813a1c1416c3a96aa7312869a65822836078479a8fa425c0d3f25e9f8dbc'
\ir cp07_extra_story.sql
