/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP08 Phase 7 (#163) Channel Automation smoke in a real browser against a LOCAL app and a LOCAL, disposable Supabase stack.
 * Owner / HUB manager / HUB viewer / outsider authorization, search + filters, current-page bulk (Off/Semi only), desktop and 320px
 * mobile bulk sheet (no horizontal overflow, >=44px targets, aria-expanded, Esc + focus return), Light/Dark.
 * Direct SQL is used only for fixtures (project, HUB, channels, memberships) and to read stored state.
 * REFUSES to run unless BASE_URL and LOCAL_DB_URL are localhost. No OpenAI, no RSS, no provider/network sends.
 *
 *   npm run test:e2e:local -- channel-automation
 *   (or) BASE_URL=http://127.0.0.1:3100 LOCAL_DB_URL=postgresql://...@127.0.0.1:54322/postgres node tests/e2e/channel-automation.cjs
 */
const { execFileSync } = require("node:child_process");
const playwright = require("playwright");
const { createFirstWorkspace } = require("./lib/workspace.cjs");

const BASE_URL = (process.env.BASE_URL || "http://localhost:3000").replace(/\/$/, "");
const DB_URL = process.env.LOCAL_DB_URL || "";
const LOCAL = /^(https?:\/\/|postgres(ql)?:\/\/[^@]*@)(localhost|127\.0\.0\.1)(:\d+)?(\/|$)/;
if (!LOCAL.test(BASE_URL) || !LOCAL.test(DB_URL)) {
  console.error("Refusing to run: BASE_URL and LOCAL_DB_URL must both point to localhost / 127.0.0.1.");
  process.exit(2);
}
const BROWSER = process.env.E2E_BROWSER || "chromium";
if (!["chromium", "firefox", "webkit"].includes(BROWSER)) {
  console.error("Refusing to run: E2E_BROWSER must be chromium, firefox or webkit.");
  process.exit(2);
}

const stamp = Date.now();
const PASSWORD = "e2e-password-123";
let failures = 0;
const problems = [];
const contexts = [];
const check = (ok, message) => {
  if (ok) console.log(`  ok - ${message}`);
  else { failures += 1; console.log(`  FAIL - ${message}`); }
};
const sql = (query) => execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-c", query], { encoding: "utf8" }).trim();
const q = (v) => `'${String(v).replace(/'/g, "''")}'`;
const tid = (id) => `[data-testid="${id}"]`;
const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1);

// A URL/load event is not proof that Next's streamed server-rendered content has arrived.
// Wait for the exact final row set (not merely a list container or a count), with a finite timeout.
// This also rules out a stale list from the preceding filter and does not retry any write action.
const ROW = '[data-testid^="ca-row-"]';
const UI_TIMEOUT = 15000;
const ALL_CHANNELS = ["Alpha TG", "Beta DC", "Gamma DC"];
async function waitForRows(page, expected) {
  await page.locator(tid("ca-list")).waitFor({ state: "visible", timeout: UI_TIMEOUT });
  await page.waitForFunction(({ selector, names }) => {
    const rows = Array.from(document.querySelectorAll(selector));
    const actual = rows.map((row) => row.querySelector("h3")?.textContent?.trim()).sort();
    return actual.length === names.length && actual.every((name, i) => name === names[i]);
  }, { selector: ROW, names: [...expected].sort() }, { polling: 100, timeout: UI_TIMEOUT });
}
async function waitVisible(page, selector) {
  await page.locator(selector).waitFor({ state: "visible", timeout: UI_TIMEOUT });
}

const CANCELLED = /abort|cancel|NS_BINDING_ABORTED|ERR_ABORTED/i;
const diag = { failed: [], responses: [], consoleErrors: [], pageErrors: [] };
const isRsc = (u) => /[?&]_rsc=/.test(u);

// WebKit prints "<url> due to access control checks"; url may be absolute or "/host:port/path". Host must equal BASE_URL's host.
function parseAccessControlTarget(text) {
  const m = /([^\s"']+) due to access control checks/i.exec(text);
  if (!m) return "";
  const base = new URL(BASE_URL);
  const raw = m[1].replace(/^https?:/i, "").replace(/^\/+/, "");
  const slash = raw.indexOf("/");
  const hostPart = slash === -1 ? raw : raw.slice(0, slash);
  if (hostPart.toLowerCase() !== base.host.toLowerCase()) return "";
  return `${base.origin}${slash === -1 ? "/" : raw.slice(slash)}`;
}

// Excused ONLY: an exact same-origin ?_rsc= request of the same actor with a cancel/abort requestfailed and no HTTP >= 400 response.
// Also excused: the outsider's own document navigation that got a 403/404 (console "Failed to load resource" for that exact url).
function classify() {
  const origin = new URL(BASE_URL).origin;
  const cancelledRsc = (label, target) => target.startsWith(origin) && isRsc(target)
    && diag.failed.some((f) => f.label === label && f.url === target && CANCELLED.test(f.failure))
    && !diag.responses.some((r) => r.label === label && r.url === target && r.status >= 400);
  for (const e of diag.pageErrors) {
    if (!cancelledRsc(e.label, parseAccessControlTarget(e.text))) problems.push(`pageerror ${e.label}: ${e.text}`);
  }
  for (const e of diag.consoleErrors) {
    const target = parseAccessControlTarget(e.text);
    if (target && cancelledRsc(e.label, target)) continue;
    const deniedDoc = e.label === "outsider" && /Failed to load resource/i.test(e.text) && e.url
      && diag.responses.some((r) => r.label === "outsider" && r.url === e.url && r.nav && [403, 404].includes(r.status));
    if (!deniedDoc) problems.push(`console ${e.label}: ${e.text}`);
  }
  for (const f of diag.failed) if (!CANCELLED.test(f.failure)) problems.push(`requestfailed ${f.label}: ${f.url} (${f.failure})`);
  for (const r of diag.responses) if (r.status >= 500) problems.push(`HTTP ${r.status} ${r.label}: ${r.url}`);
}

async function signUp(browser, label, options = {}) {
  const context = await browser.newContext(options);
  contexts.push(context);
  const page = await context.newPage();
  // Quiet window before deliberate full navigations so in-flight RSC prefetches are not cancelled by our own goto.
  const inflight = new Set();
  let lastRsc = Date.now();
  page.on("request", (r) => { if (isRsc(r.url())) { inflight.add(r); lastRsc = Date.now(); } });
  page.on("requestfinished", (r) => { inflight.delete(r); lastRsc = Date.now(); });
  page.on("requestfailed", (r) => { inflight.delete(r); lastRsc = Date.now(); });
  const realGoto = page.goto.bind(page);
  page.goto = async (url, opts) => {
    const deadline = Date.now() + 8000;
    while ((inflight.size > 0 || Date.now() - lastRsc < 700) && Date.now() < deadline) await new Promise((res) => setTimeout(res, 100));
    return realGoto(url, opts);
  };
  page.on("pageerror", (e) => diag.pageErrors.push({ label, text: e.message }));
  page.on("console", (m) => { if (m.type() === "error") diag.consoleErrors.push({ label, text: m.text(), url: m.location().url || "" }); });
  page.on("requestfailed", (r) => diag.failed.push({ label, url: r.url(), failure: r.failure()?.errorText || "" }));
  page.on("response", (r) => diag.responses.push({ label, url: r.url(), status: r.status(), nav: r.request().isNavigationRequest() }));
  const email = `ca-${label}-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', PASSWORD);
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  return { context, page, id: sql(`select id from auth.users where email = ${q(email)}`) };
}

(async () => {
  console.log(`Channel Automation E2E against ${BASE_URL} (${BROWSER})`);
  const browser = await playwright[BROWSER].launch({ executablePath: BROWSER === "chromium" ? process.env.CHROMIUM_PATH || undefined : undefined });
  try {
    const owner = await signUp(browser, "owner", { viewport: { width: 1280, height: 900 } });
    const manager = await signUp(browser, "manager");
    const viewer = await signUp(browser, "viewer");
    const outsider = await signUp(browser, "outsider");
    const ws = await createFirstWorkspace(owner.page, `E2E CA ${stamp}`);
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(ws)}, ${q(manager.id)}, 'admin'), (${q(ws)}, ${q(viewer.id)}, 'member')`);
    // Fixtures: one project, one HUB (inert), three channels with distinct names/platforms. No credentials, no sends.
    // CP05 triggers need auth.uid(): set the owner's JWT claims transaction-locally in the same psql -c session (DO block => no output pollution).
    const asOwner = (stmt) => sql(`do $$ begin perform set_config('request.jwt.claims', '{"sub":"${owner.id}","role":"authenticated"}', true); perform set_config('request.jwt.claim.sub', '${owner.id}', true); end $$; ${stmt}`);
    const project = asOwner(`insert into public.content_projects (workspace_id, name) values (${q(ws)}, 'E2E CA project') returning id`).split("\n")[0];
    const hub = asOwner(`insert into public.hubs (workspace_id, project_id, name, slug) values (${q(ws)}, ${q(project)}, 'E2E CA hub', 'e2e-ca-${stamp}') returning id`).split("\n")[0];
    asOwner(`insert into public.hub_members (workspace_id, hub_id, user_id, role) values (${q(ws)}, ${q(hub)}, ${q(manager.id)}, 'manager'), (${q(ws)}, ${q(hub)}, ${q(viewer.id)}, 'viewer')`);
    asOwner(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) values (${q(ws)}, ${q(hub)}, 'telegram', 'Alpha TG', '-100910001'), (${q(ws)}, ${q(hub)}, 'discord', 'Beta DC', '910002'), (${q(ws)}, ${q(hub)}, 'discord', 'Gamma DC', '910003')`);
    const url = `${BASE_URL}/w/${ws}/channel-automation?hub=${hub}`;
    const approvalsBefore = sql(`select count(*) from public.cp08_approvals where workspace_id = ${q(ws)}`);
    const deliveriesBefore = sql(`select count(*) from public.pq_deliveries where workspace_id = ${q(ws)}`);

    console.log("Owner — desktop");
    const op = owner.page;
    await op.goto(url);
    await waitForRows(op, ALL_CHANNELS);
    await waitVisible(op, tid("ca-bulk"));
    check((await op.locator(ROW).count()) === 3, "owner sees 3 channel rows");
    check(await noOverflow(op), "desktop: no horizontal overflow");
    check(await op.locator(tid("ca-bulk")).isVisible(), "desktop: bulk bar inline");
    check(!(await op.locator(tid("ca-bulk-toggle")).isVisible()), "desktop: sheet toggle hidden");
    await op.fill(tid("ca-filter-q"), "Beta");
    await op.click('form[role="search"] button[type="submit"]');
    await op.waitForURL(/q=Beta/);
    await waitForRows(op, ["Beta DC"]);
    check((await op.locator(ROW).count()) === 1, "search by name narrows to 1 row (server-side)");
    await op.goto(`${url}&platform=discord`);
    await waitForRows(op, ["Beta DC", "Gamma DC"]);
    check((await op.locator(ROW).count()) === 2, "platform filter narrows to 2 rows");
    // 7.1-C: group + parent-stop filters (DB-side). Inert fixture: one group holding only Gamma; group/HUB stops stay inactive (no send path exists on this page).
    const grp = asOwner(`insert into public.channel_groups (workspace_id, hub_id, name) values (${q(ws)}, ${q(hub)}, 'E2E CA group') returning id`).split("\n")[0];
    asOwner(`insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) select ${q(ws)}, ${q(hub)}, ${q(grp)}, id from public.social_channels where hub_id = ${q(hub)} and name = 'Gamma DC'`);
    await op.goto(`${url}&group=${grp}`);
    await waitForRows(op, ["Gamma DC"]);
    check((await op.locator(ROW).count()) === 1, "group filter narrows to the member (server-side)");
    await op.goto(`${url}&parent=not_blocked`);
    await waitForRows(op, ALL_CHANNELS);
    check((await op.locator(ROW).count()) === 3, "parent filter not_blocked: HUB and group stops known inactive => all 3");
    await op.goto(`${url}&parent=blocked`);
    await op.locator(tid("empty-state")).waitFor({ state: "visible", timeout: UI_TIMEOUT });
    check((await op.locator(ROW).count()) === 0, "parent filter blocked: nothing is blocked, empty (not unfiltered)");
    await op.goto(`${url}&group=not-a-uuid`);
    await op.locator(tid("ca-error")).waitFor({ state: "visible", timeout: UI_TIMEOUT });
    check((await op.locator(ROW).count()) === 0, "invalid group filter is an explicit error, never a broadened list");
    await op.goto(`${url}&q=zzz-none`);
    const empty = op.locator(tid("empty-state")).getByText("Không có kênh khớp bộ lọc", { exact: true });
    await empty.waitFor({ state: "visible", timeout: UI_TIMEOUT });
    check(await empty.isVisible() && (await op.locator(ROW).count()) === 0, "filtered-empty state is shown");

    console.log("Owner — current-page bulk (Semi)");
    await op.goto(url);
    await waitForRows(op, ALL_CHANNELS);
    await waitVisible(op, tid("ca-bulk"));
    const boxes = op.locator('input[name="channel"]');
    await boxes.nth(0).check();
    await boxes.nth(1).check();
    check(await op.locator(`${tid("ca-bulk")} button[type="submit"]`).isDisabled(), "bulk: empty patch (everything 'Giữ nguyên') cannot be submitted");
    // new rows take the closed defaults (0 / 0 / 60); a patch that touched only the mode must not change any other stored value
    const untouched = () => sql(`select coalesce(sum(daily_quota), 0) || ':' || coalesce(sum(days_mask), 0) || ':' || coalesce(sum(min_gap_minutes - 60), 0) from public.cp08_channel_automation where hub_id = ${q(hub)}`);
    const cfgBefore = untouched();
    await op.selectOption(tid("ca-bulk-target"), "semi");
    await op.click(`${tid("ca-bulk")} button[type="submit"]`);
    await op.waitForSelector(tid("ca-bulk-result"));
    check(/2\/2/.test(await op.locator(tid("ca-bulk-result")).innerText()), "bulk reports per-item result 2/2");
    check(sql(`select count(*) from public.cp08_channel_automation where hub_id = ${q(hub)} and configured_mode = 'semi'`) === "2", "stored state: exactly the 2 selected channels are Semi");
    check(untouched() === cfgBefore, "bulk patch left schedule/quota/gap of every row untouched");
    check((await boxes.nth(0).isChecked()) === false && (await op.locator(`${tid("ca-bulk")} button[type="submit"]`).isDisabled()), "bulk: selection and patch reset after a result, submit disabled (no accidental retry)");
    check((await op.locator(tid("ca-bulk-result")).innerText()).length > 0, "bulk: per-item outcome stays visible after reset");
    check((await op.locator(`${tid("ca-bulk-optin")} option[value="on"]`).count()) === 0, "bulk: persistent opt-in 'on' is not offered without Owner + Auto");
    check(sql(`select count(*) from public.cp08_approvals where workspace_id = ${q(ws)}`) === approvalsBefore, "no approval/send side effect from configuring");

    console.log("Owner — mobile 320px bulk sheet");
    await op.setViewportSize({ width: 320, height: 700 });
    await op.goto(url);
    await waitForRows(op, ALL_CHANNELS);
    await waitVisible(op, tid("ca-bulk-toggle"));
    check(await noOverflow(op), "320px: no horizontal overflow (cards)");
    const toggle = op.locator(tid("ca-bulk-toggle"));
    check(await toggle.isVisible(), "320px: sheet toggle visible");
    check((await toggle.boundingBox()).height >= 44, "320px: toggle target >= 44px");
    check((await toggle.getAttribute("aria-expanded")) === "false", "toggle is collapsed (aria-expanded=false)");
    check(!(await op.locator(tid("ca-bulk")).isVisible()), "sheet form hidden while collapsed");
    await toggle.click();
    await waitVisible(op, `${tid("ca-bulk-toggle")}[aria-expanded="true"]`);
    await waitVisible(op, tid("ca-bulk"));
    check((await toggle.getAttribute("aria-expanded")) === "true" && (await op.locator(tid("ca-bulk")).isVisible()), "toggle opens the sheet");
    check(await noOverflow(op), "320px: no horizontal overflow with sheet open");
    await op.keyboard.press("Escape");
    await op.locator(tid("ca-bulk")).waitFor({ state: "hidden", timeout: UI_TIMEOUT });
    await waitVisible(op, `${tid("ca-bulk-toggle")}[aria-expanded="false"]`);
    await op.waitForFunction((selector) => document.activeElement === document.querySelector(selector), tid("ca-bulk-toggle"), { polling: 100, timeout: UI_TIMEOUT });
    check(!(await op.locator(tid("ca-bulk")).isVisible()), "Escape closes the sheet");
    check(await toggle.evaluate((el) => el === document.activeElement), "focus returns to the toggle");
    check((await op.locator("#ca-bulk").count()) === 1, "exactly one #ca-bulk form (no duplicate ids)");
    await op.emulateMedia({ colorScheme: "dark" });
    check(await noOverflow(op), "dark scheme: no horizontal overflow");

    console.log("Owner — 7.1-C large inert HUB (isolated 2nd HUB, 120 channels > one page)");
    // Separate HUB so the three-channel fixture above stays untouched. 120 inert channels "Bulk 001".."Bulk 120" (pages: 1-50 / 51-100 / 101-120); group holds 061-063 + 111-115 only (all beyond what an unfiltered page 1 shows).
    await op.setViewportSize({ width: 1280, height: 900 });
    // A workspace/project pair can own only one HUB (hubs_workspace_project_key).
    const project2 = asOwner(`insert into public.content_projects (workspace_id, name) values (${q(ws)}, 'E2E CA big project') returning id`).split("\n")[0];
    const hub2 = asOwner(`insert into public.hubs (workspace_id, project_id, name, slug) values (${q(ws)}, ${q(project2)}, 'E2E CA big hub', 'e2e-ca-big-${stamp}') returning id`).split("\n")[0];
    asOwner(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) select ${q(ws)}, ${q(hub2)}, 'telegram', 'Bulk ' || lpad(i::text, 3, '0'), '-100' || lpad((9200000 + i)::text, 10, '0') from generate_series(1, 120) i`);
    const grp2 = asOwner(`insert into public.channel_groups (workspace_id, hub_id, name) values (${q(ws)}, ${q(hub2)}, 'E2E big group') returning id`).split("\n")[0];
    asOwner(`insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) select ${q(ws)}, ${q(hub2)}, ${q(grp2)}, id from public.social_channels where hub_id = ${q(hub2)} and (name between 'Bulk 061' and 'Bulk 063' or name between 'Bulk 111' and 'Bulk 115')`);
    const names = (from, to) => Array.from({ length: to - from + 1 }, (_, i) => `Bulk ${String(from + i).padStart(3, "0")}`);
    const url2 = `${BASE_URL}/w/${ws}/channel-automation?hub=${hub2}`;
    await op.goto(url2);
    await waitForRows(op, names(1, 50));
    check((await op.locator(ROW).count()) === 50, "big HUB page 1: exactly 50 rows (lookahead row never rendered)");
    await op.goto(`${url2}&page=3`);
    await waitForRows(op, names(101, 120));
    await op.goto(`${url2}&group=${grp2}`);
    await waitForRows(op, [...names(61, 63), ...names(111, 115)]);
    check((await op.locator(ROW).count()) === 8, "group filter: 8 members that sit beyond page 1 are all listed");
    await op.goto(`${url2}&group=${grp2}&q=Bulk%2011&parent=not_blocked&platform=telegram`);
    await waitForRows(op, names(111, 115));
    check((await op.locator(ROW).count()) === 5, "combined group + search + parent + platform filters narrow exactly");
    await op.goto(`${url2}&parent=not_blocked`);
    await waitForRows(op, names(1, 50));
    await op.locator('input[name="channel"]').nth(0).check();
    await op.getByRole("link", { name: "Trang sau" }).click();
    await waitForRows(op, names(51, 100));
    check((await op.locator('input[name="channel"]:checked').count()) === 0, "page navigation resets the selection");
    check((await op.getByRole("link", { name: "Trang sau" }).count()) === 1, "filtered pagination keeps the next link on a full page with more results");
    // exact filtered bulk binding: check one on-page row, forge an OFF-page id (Bulk 001, filter excludes it) and a second outside-filter id (Bulk 120); only the on-page row may change.
    await op.goto(`${url2}&group=${grp2}`);
    await waitForRows(op, [...names(61, 63), ...names(111, 115)]);
    const idOf = (n) => sql(`select id from public.social_channels where hub_id = ${q(hub2)} and name = ${q(n)}`);
    await op.locator('input[name="channel"]').nth(0).check();
    await op.evaluate((forged) => { for (const v of forged) { const i = document.createElement("input"); i.type = "checkbox"; i.name = "channel"; i.value = `${v}|0`; i.checked = true; i.setAttribute("form", "ca-bulk"); document.body.appendChild(i); } }, [idOf("Bulk 001"), idOf("Bulk 120")]);
    await op.selectOption(tid("ca-bulk-target"), "semi");
    await op.click(`${tid("ca-bulk")} button[type="submit"]`);
    await op.waitForSelector(tid("ca-bulk-result"));
    check(sql(`select count(*) from public.cp08_channel_automation where hub_id = ${q(hub2)}`) === "1", "bulk binding: only the 1 on-page selection was written; forged off-page ids were refused");
    check(sql(`select count(*) from public.cp08_channel_automation where hub_id = ${q(hub2)} and channel_id in (${q(idOf("Bulk 001"))}, ${q(idOf("Bulk 120"))})`) === "0", "off-page / outside-filter channels have no stored config");

    console.log("Manager / viewer / outsider");
    await manager.page.goto(url);
    await waitForRows(manager.page, ALL_CHANNELS);
    await waitVisible(manager.page, tid("ca-bulk"));
    check(await manager.page.locator(tid("ca-bulk")).count() === 1, "HUB manager can configure (bulk present)");
    // The Mode *filter* legitimately lists Auto (read/filter only); only configuration controls (row selects, bulk form) must not offer it.
    check((await manager.page.locator(`[data-testid^="ca-row-"] select option[value="auto"], ${tid("ca-bulk")} option[value="auto"]`).count()) === 0, "manager is not offered Auto in configuration controls");
    await viewer.page.goto(url);
    await waitForRows(viewer.page, ALL_CHANNELS);
    await waitVisible(viewer.page, tid("ca-readonly"));
    check(await viewer.page.locator(tid("ca-readonly")).isVisible(), "HUB viewer is read-only");
    check((await viewer.page.locator(tid("ca-bulk")).count()) === 0, "viewer has no bulk controls");
    // 7.1-A: every row shows an effective-mode layer and an effective-quota line from the read-only snapshot; fixtures are inert (send OFF) so nothing may read as running/allowed.
    const effTexts = await viewer.page.locator('[data-testid="ca-layer-effective"] dd').allInnerTexts();
    check(effTexts.length > 0 && effTexts.every((t) => /Tắt|bị chặn|Không xác định|chưa phát hiện chặn/.test(t)), "viewer: effective layer is Tắt / bị chặn / Không xác định (never running)");
    check((await viewer.page.locator('[data-testid="ca-quota-effective"]').count()) === effTexts.length, "viewer: one effective-quota line per row");
    check(!/đang chạy|được phép gửi/i.test(await viewer.page.locator("body").innerText()), "viewer: no running/allowed claim");
    // Next App Router may stream the not-found UI with HTTP 200: assert rendered denial + URL + absence of data, not the status alone.
    await outsider.page.goto(url);
    await outsider.page.waitForLoadState("domcontentloaded");
    await outsider.page.waitForSelector("text=/404|không tìm thấy|not found/i", { timeout: 10000 }).catch(() => {});
    const outsiderText = await outsider.page.locator("body").innerText();
    check(outsider.page.url().startsWith(`${BASE_URL}/w/${ws}/channel-automation`), "outsider stays on the requested URL (no redirect to data)");
    check(/404|không tìm thấy|not found/i.test(outsiderText), "outsider sees the rendered not-found UI");
    check((await outsider.page.locator(`${tid("ca-list")}, ${tid("ca-bulk")}, [data-testid^="ca-row-"]`).count()) === 0, "outsider sees no Channel Automation controls");
    check(!/Alpha TG|Beta DC|Gamma DC|E2E CA hub/.test(outsiderText), "outsider page leaks no channel/HUB names");

    console.log("Zero side effects");
    check(sql(`select count(*) from public.cp08_approvals where workspace_id = ${q(ws)}`) === approvalsBefore, "approvals unchanged after the whole run");
    check(sql(`select count(*) from public.pq_deliveries where workspace_id = ${q(ws)}`) === deliveriesBefore, "no pq_deliveries / send evidence created");
    classify();
    check(problems.length === 0, `no pageerror / console error / failed request (${problems.slice(0, 3).join(" | ")})`);
  } finally {
    await Promise.all(contexts.map((c) => c.close().catch(() => {})));
    await browser.close();
  }
  if (failures > 0) { console.error(`${failures} check(s) failed`); process.exit(1); }
  console.log("Channel Automation E2E passed");
})().catch((e) => { console.error(e); process.exit(1); });
