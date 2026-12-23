/**
 * Single source of the Channel Automation (CP08 7.1) fixture SQL. Used by tests/e2e/channel-automation.cjs (live app) AND by
 * scripts/eqg-fixture-preflight.cjs (disposable DB, no browser/app), so a unique/FK/check mistake fails in seconds, not in E2E.
 * `run(sql)` executes one statement as the fixture owner and returns its first output line (callers supply auth.uid() claims).
 * A (workspace, project) pair can own only ONE hub (hubs_workspace_project_key): every hub gets its own project.
 */
const q = (v) => `'${String(v).replace(/'/g, "''")}'`;
const first = (out) => String(out).split("\n")[0];

function project(run, ws, name) {
  return first(run(`insert into public.content_projects (workspace_id, name) values (${q(ws)}, ${q(name)}) returning id`));
}
function hub(run, ws, projectId, name, slug) {
  return first(run(`insert into public.hubs (workspace_id, project_id, name, slug) values (${q(ws)}, ${q(projectId)}, ${q(name)}, ${q(slug)}) returning id`));
}
/** One project + one inert HUB + manager/viewer memberships + three channels (Alpha TG, Beta DC, Gamma DC). */
function baseHub(run, { ws, manager, viewer, stamp }) {
  const projectId = project(run, ws, "E2E CA project");
  const hubId = hub(run, ws, projectId, "E2E CA hub", `e2e-ca-${stamp}`);
  run(`insert into public.hub_members (workspace_id, hub_id, user_id, role) values (${q(ws)}, ${q(hubId)}, ${q(manager)}, 'manager'), (${q(ws)}, ${q(hubId)}, ${q(viewer)}, 'viewer')`);
  run(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) values (${q(ws)}, ${q(hubId)}, 'telegram', 'Alpha TG', '-100910001'), (${q(ws)}, ${q(hubId)}, 'discord', 'Beta DC', '910002'), (${q(ws)}, ${q(hubId)}, 'discord', 'Gamma DC', '910003')`);
  return { projectId, hubId };
}
/** Group holding only Gamma DC. */
function baseGroup(run, { ws, hubId }) {
  const grp = first(run(`insert into public.channel_groups (workspace_id, hub_id, name) values (${q(ws)}, ${q(hubId)}, 'E2E CA group') returning id`));
  run(`insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) select ${q(ws)}, ${q(hubId)}, ${q(grp)}, id from public.social_channels where hub_id = ${q(hubId)} and name = 'Gamma DC'`);
  return grp;
}
/** Isolated 2nd HUB (own project) with 120 inert channels "Bulk 001".."Bulk 120". */
function bigHub(run, { ws, stamp }) {
  const projectId = project(run, ws, "E2E CA big project");
  const hubId = hub(run, ws, projectId, "E2E CA big hub", `e2e-ca-big-${stamp}`);
  run(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) select ${q(ws)}, ${q(hubId)}, 'telegram', 'Bulk ' || lpad(i::text, 3, '0'), '-100' || lpad((9200000 + i)::text, 10, '0') from generate_series(1, 120) i`);
  return { projectId, hubId };
}
/** Group holding Bulk 061-063 and 111-115 only. */
function bigGroup(run, { ws, hubId }) {
  const grp = first(run(`insert into public.channel_groups (workspace_id, hub_id, name) values (${q(ws)}, ${q(hubId)}, 'E2E big group') returning id`));
  run(`insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) select ${q(ws)}, ${q(hubId)}, ${q(grp)}, id from public.social_channels where hub_id = ${q(hubId)} and (name between 'Bulk 061' and 'Bulk 063' or name between 'Bulk 111' and 'Bulk 115')`);
  return grp;
}

module.exports = { q, project, hub, baseHub, baseGroup, bigHub, bigGroup };
