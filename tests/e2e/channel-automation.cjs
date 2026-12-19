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

async function signUp(browser, label, options = {}) {
  const context = await browser.newContext(options);
  contexts.push(context);
  const page = await context.newPage();
  // Genuine failures stay fatal (no blanket suppression); only requests the browser itself cancelled (navigation/RSC prefetch aborts) are ignored.
  page.on("pageerror", (e) => problems.push(`pageerror ${label}: ${e.message}`));
  page.on("console", (m) => { if (m.type() === "error" && !(label === "outsider" && /Failed to load resource.*40[34]/.test(m.text()))) problems.push(`console ${label}: ${m.text()}`); });
  page.on("requestfailed", (r) => { if (!/ERR_ABORTED|NS_BINDING_ABORTED|cancel/i.test(r.failure()?.errorText || "")) problems.push(`requestfailed ${label}: ${r.url()}`); });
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
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(ws)}, ${q(manager.id)}, 'member'), (${q(ws)}, ${q(viewer.id)}, 'member')`);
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
    await op.waitForSelector(tid("ca-list"));
    check((await op.locator('[data-testid^="ca-row-"]').count()) === 3, "owner sees 3 channel rows");
    check(await noOverflow(op), "desktop: no horizontal overflow");
    check(await op.locator(tid("ca-bulk")).isVisible(), "desktop: bulk bar inline");
    check(!(await op.locator(tid("ca-bulk-toggle")).isVisible()), "desktop: sheet toggle hidden");
    await op.fill(tid("ca-filter-q"), "Beta");
    await op.click('form[role="search"] button[type="submit"]');
    await op.waitForURL(/q=Beta/);
    check((await op.locator('[data-testid^="ca-row-"]').count()) === 1, "search by name narrows to 1 row (server-side)");
    await op.goto(`${url}&platform=discord`);
    check((await op.locator('[data-testid^="ca-row-"]').count()) === 2, "platform filter narrows to 2 rows");
    await op.goto(`${url}&q=zzz-none`);
    check(/Không có kênh khớp bộ lọc/.test(await op.locator("body").innerText()), "filtered-empty state is shown");

    console.log("Owner — current-page bulk (Semi)");
    await op.goto(url);
    const boxes = op.locator('input[name="channel"]');
    await boxes.nth(0).check();
    await boxes.nth(1).check();
    await op.click(`${tid("ca-bulk")} button[type="submit"]`);
    await op.waitForSelector(tid("ca-bulk-result"));
    check(/2\/2/.test(await op.locator(tid("ca-bulk-result")).innerText()), "bulk reports per-item result 2/2");
    check(sql(`select count(*) from public.cp08_channel_automation where hub_id = ${q(hub)} and configured_mode = 'semi'`) === "2", "stored state: exactly the 2 selected channels are Semi");
    check(sql(`select count(*) from public.cp08_approvals where workspace_id = ${q(ws)}`) === approvalsBefore, "no approval/send side effect from configuring");

    console.log("Owner — mobile 320px bulk sheet");
    await op.setViewportSize({ width: 320, height: 700 });
    await op.goto(url);
    await op.waitForSelector(tid("ca-list"));
    check(await noOverflow(op), "320px: no horizontal overflow (cards)");
    const toggle = op.locator(tid("ca-bulk-toggle"));
    check(await toggle.isVisible(), "320px: sheet toggle visible");
    check((await toggle.boundingBox()).height >= 44, "320px: toggle target >= 44px");
    check((await toggle.getAttribute("aria-expanded")) === "false", "toggle is collapsed (aria-expanded=false)");
    check(!(await op.locator(tid("ca-bulk")).isVisible()), "sheet form hidden while collapsed");
    await toggle.click();
    check((await toggle.getAttribute("aria-expanded")) === "true" && (await op.locator(tid("ca-bulk")).isVisible()), "toggle opens the sheet");
    check(await noOverflow(op), "320px: no horizontal overflow with sheet open");
    await op.keyboard.press("Escape");
    check(!(await op.locator(tid("ca-bulk")).isVisible()), "Escape closes the sheet");
    check(await toggle.evaluate((el) => el === document.activeElement), "focus returns to the toggle");
    check((await op.locator("#ca-bulk").count()) === 1, "exactly one #ca-bulk form (no duplicate ids)");
    await op.emulateMedia({ colorScheme: "dark" });
    check(await noOverflow(op), "dark scheme: no horizontal overflow");

    console.log("Manager / viewer / outsider");
    await manager.page.goto(url);
    check(await manager.page.locator(tid("ca-bulk")).count() === 1, "HUB manager can configure (bulk present)");
    // The Mode *filter* legitimately lists Auto (read/filter only); only configuration controls (row selects, bulk form) must not offer it.
    check((await manager.page.locator(`[data-testid^="ca-row-"] select option[value="auto"], ${tid("ca-bulk")} option[value="auto"]`).count()) === 0, "manager is not offered Auto in configuration controls");
    await viewer.page.goto(url);
    check(await viewer.page.locator(tid("ca-readonly")).isVisible(), "HUB viewer is read-only");
    check((await viewer.page.locator(tid("ca-bulk")).count()) === 0, "viewer has no bulk controls");
    // Next App Router may stream the not-found UI with HTTP 200: assert rendered denial + URL + absence of data, not the status alone.
    await outsider.page.goto(url);
    await outsider.page.waitForLoadState("domcontentloaded");
    const outsiderText = await outsider.page.locator("body").innerText();
    check(outsider.page.url().startsWith(`${BASE_URL}/w/${ws}/channel-automation`), "outsider stays on the requested URL (no redirect to data)");
    check(/404|không tìm thấy|not found/i.test(outsiderText), "outsider sees the rendered not-found UI");
    check((await outsider.page.locator(`${tid("ca-list")}, ${tid("ca-bulk")}, [data-testid^="ca-row-"]`).count()) === 0, "outsider sees no Channel Automation controls");
    check(!/Alpha TG|Beta DC|Gamma DC|E2E CA hub/.test(outsiderText), "outsider page leaks no channel/HUB names");

    console.log("Zero side effects");
    check(sql(`select count(*) from public.cp08_approvals where workspace_id = ${q(ws)}`) === approvalsBefore, "approvals unchanged after the whole run");
    check(sql(`select count(*) from public.pq_deliveries where workspace_id = ${q(ws)}`) === deliveriesBefore, "no pq_deliveries / send evidence created");
    check(problems.length === 0, `no pageerror / console error / failed request (${problems.slice(0, 3).join(" | ")})`);
  } finally {
    await Promise.all(contexts.map((c) => c.close().catch(() => {})));
    await browser.close();
  }
  if (failures > 0) { console.error(`${failures} check(s) failed`); process.exit(1); }
  console.log("Channel Automation E2E passed");
})().catch((e) => { console.error(e); process.exit(1); });
