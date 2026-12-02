/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP01 smart entry E2E (LOCAL stack only): 0 / 1 / N workspaces, remembered default, revoked and forged default,
 * explicit picker, safe deep link, malicious redirect, role/tenant isolation, rollback flag-independent checks and the
 * mobile drawer (open, focus, Escape, backdrop, close on navigation, scroll lock, no horizontal overflow).
 *
 *   BASE_URL=http://127.0.0.1:3100 LOCAL_DB_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres node tests/e2e/entry-routing.cjs
 * Browser: BROWSER=chromium|firefox|webkit (default chromium).
 */
const { execFileSync } = require("node:child_process");
const playwright = require("playwright");
const { LANDING, WORKSPACE_HOME, createFirstWorkspace } = require("./lib/workspace.cjs");

const BASE_URL = (process.env.BASE_URL || "http://localhost:3000").replace(/\/$/, "");
const DB_URL = process.env.LOCAL_DB_URL || "";
const LOCAL = /^(https?:\/\/|postgres(ql)?:\/\/[^@]*@)(localhost|127\.0\.0\.1)(:\d+)?(\/|$)/;
if (!LOCAL.test(BASE_URL) || !LOCAL.test(DB_URL)) {
  console.error("Refusing to run: BASE_URL and LOCAL_DB_URL must both point to localhost / 127.0.0.1.");
  process.exit(2);
}
const stamp = Date.now();
const PASSWORD = "e2e-password-123";
const COOKIE = "cp_default_workspace";
let failures = 0;
function check(condition, message) {
  if (condition) console.log(`  ok - ${message}`);
  else { failures += 1; console.log(`  FAIL - ${message}`); }
}
function sql(query) {
  return execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-c", query], { encoding: "utf8" }).trim();
}
const q = (value) => `'${String(value).replace(/'/g, "''")}'`;

async function signUp(browser, label, options = {}) {
  const context = await browser.newContext(options);
  const page = await context.newPage();
  const email = `entry-${label}-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', PASSWORD);
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  return { context, page, email, id: sql(`select id from auth.users where email = ${q(email)}`) };
}
async function login(page, email, next) {
  await page.goto(`${BASE_URL}/login${next ? `?next=${encodeURIComponent(next)}` : ""}`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', PASSWORD);
  await page.click('button[type="submit"]');
  // Landing is /dashboard or /w/{id}; a safe deep link lands on its own sub-route. Callers assert the exact path.
  await page.waitForURL((url) => !url.pathname.startsWith("/login"), { timeout: 20000 });
  await page.waitForLoadState("load"); // let the post-login redirect chain settle before the caller navigates (Firefox aborts it otherwise)
}
// The drawer hides via a 200ms visibility transition, so "closed" is awaited (bounded), not sampled instantly.
const becomesHidden = (locator) => locator.waitFor({ state: "hidden", timeout: 3000 }).then(() => true, () => false);
const path = (page) => new URL(page.url()).pathname + new URL(page.url()).search;

(async () => {
  const browser = await playwright[process.env.BROWSER || "chromium"].launch();
  try {
    // 0 workspaces: creation help stays on /dashboard.
    const user = await signUp(browser, "main");
    check(path(user.page) === "/dashboard", "0 workspaces: stays on /dashboard with the creation form");
    check(await user.page.locator('input[name="name"]').isVisible(), "0 workspaces: creation form is shown");

    // 1 workspace: straight to Overview; every later visit too.
    const w1 = await createFirstWorkspace(user.page, `Entry A ${stamp}`);
    await user.page.goto(`${BASE_URL}/dashboard`);
    check(WORKSPACE_HOME.test(user.page.url()) && user.page.url().endsWith(w1), "1 workspace: /dashboard enters /w/{id} directly");
    check(await user.page.locator('[data-testid="operations-overview"]').isVisible(), "1 workspace: Operations Overview is rendered");

    // N workspaces without a default: picker.
    await user.page.goto(`${BASE_URL}/dashboard?all=1`);
    await user.page.fill('input[name="name"]', `Entry B ${stamp}`);
    await user.page.click('button:has-text("Tạo không gian làm việc")');
    await user.page.locator('[data-testid="workspace-link"]').nth(1).waitFor({ timeout: 15000 });
    const w2 = sql(`select id from public.workspaces where name = ${q(`Entry B ${stamp}`)}`);
    await user.page.goto(`${BASE_URL}/dashboard`);
    check(path(user.page) === "/dashboard" && (await user.page.locator('[data-testid="workspace-link"]').count()) === 2, "N workspaces, no default: picker lists both");

    // Remember a default, then it is entered automatically.
    await user.page.locator(`form:has(input[value="${w2}"]) button`).click();
    await user.page.waitForURL(new RegExp(`/w/${w2}$`), { timeout: 15000 });
    await user.page.goto(`${BASE_URL}/dashboard`);
    check(user.page.url().endsWith(`/w/${w2}`), "N workspaces + valid remembered default: enters the default");
    await user.page.goto(`${BASE_URL}/dashboard?all=1`);
    check(path(user.page) === "/dashboard?all=1" && (await user.page.locator('[data-testid="workspace-link"]').count()) === 2, "explicit picker (?all=1) still shows the list");

    // Revoked default: membership removed -> default ignored, no access.
    // DB invariant: a workspace must keep an owner, so a second user takes over w2 first, then the first user is removed.
    const other = await signUp(browser, "other");
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(w2)}, ${q(other.id)}, 'owner')`);
    sql(`delete from public.workspace_members where workspace_id = ${q(w2)} and user_id = ${q(user.id)}`);
    await user.page.goto(`${BASE_URL}/dashboard`);
    check(user.page.url().endsWith(`/w/${w1}`), "revoked default is ignored (falls back to the one remaining workspace)");
    const denied = await user.page.goto(`${BASE_URL}/w/${w2}`);
    check(!(await user.page.locator('[data-testid="operations-overview"]').count()) && (denied?.status() === 404 || /\/(dashboard|login)/.test(user.page.url())), "revoked workspace Overview is not reachable");

    // Forged default: someone else's workspace id in the cookie.
    const otherWs = w2; // now owned by another tenant only
    await user.context.addCookies([{ name: COOKIE, value: otherWs, url: BASE_URL }]);
    await user.page.goto(`${BASE_URL}/dashboard`);
    check(user.page.url().endsWith(`/w/${w1}`), "forged default (other tenant's workspace) is ignored");
    await user.context.addCookies([{ name: COOKIE, value: "not-a-uuid", url: BASE_URL }]);
    await user.page.goto(`${BASE_URL}/dashboard`);
    check(user.page.url().endsWith(`/w/${w1}`), "malformed default cookie is ignored");

    // Role / tenant isolation.
    await other.page.goto(`${BASE_URL}/w/${w1}`);
    check(!(await other.page.locator('[data-testid="operations-overview"]').count()), "another tenant cannot open this workspace Overview");
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(w1)}, ${q(other.id)}, 'member')`);
    await other.page.goto(`${BASE_URL}/w/${w1}`);
    check(await other.page.locator('[data-testid="operations-overview"]').isVisible(), "a member of the workspace can open the Overview (read-only)");
    check((await other.page.locator("form button[name=mode], [name=mode]").count()) === 0, "Overview has no mode control for any role");

    // Safe deep link and malicious redirect after login.
    const deep = await browser.newContext();
    const deepPage = await deep.newPage();
    await login(deepPage, user.email, `/w/${w1}/approvals`);
    check(path(deepPage) === `/w/${w1}/approvals`, "deep link /w/{id}/approvals is preserved after login");
    await deep.close();
    for (const evil of ["//evil.example", "https://evil.example/", "/\\evil.example", "javascript:alert(1)"]) {
      const ctx = await browser.newContext();
      const page = await ctx.newPage();
      await login(page, user.email, evil);
      check(new URL(page.url()).origin === new URL(BASE_URL).origin, `malicious next=${evil} stays on this origin (${path(page)})`);
      await ctx.close();
    }

    // Mobile drawer (390px).
    const phone = await signUpPhone(browser, user);
    const { page } = phone;
    await page.goto(`${BASE_URL}/w/${w1}`);
    const overflow = () => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    check((await overflow()) <= 0, "mobile: no horizontal overflow on Overview");
    check(!(await page.locator('[data-testid="nav-overview"]').isVisible()), "mobile: drawer is closed (links not visible/focusable)");
    await page.click('[data-testid="nav-menu-button"]');
    await page.locator('[data-testid="nav-overview"]').waitFor({ state: "visible", timeout: 5000 });
    check((await page.getAttribute('[data-testid="nav-menu-button"]', "aria-expanded")) === "true", "mobile: aria-expanded=true when open");
    check((await page.evaluate(() => document.body.style.overflow)) === "hidden", "mobile: body scroll is locked while open");
    check(await page.evaluate(() => document.querySelector("#cp-nav-drawer").contains(document.activeElement)), "mobile: focus moves into the drawer");
    for (let i = 0; i < 30; i += 1) await page.keyboard.press("Tab");
    check(await page.evaluate(() => document.querySelector("#cp-nav-drawer").contains(document.activeElement)), "mobile: Tab is trapped inside the drawer");
    await page.keyboard.press("Escape");
    check(await becomesHidden(page.locator('[data-testid="nav-overview"]')), "mobile: Escape closes the drawer");
    check(await page.evaluate(() => document.activeElement?.getAttribute("data-testid") === "nav-menu-button"), "mobile: focus returns to the Menu button");
    check((await page.evaluate(() => document.body.style.overflow)) !== "hidden", "mobile: scroll lock released");
    await page.click('[data-testid="nav-menu-button"]');
    await page.locator('[data-testid="nav-backdrop"]').click({ position: { x: 360, y: 300 } });
    check(await becomesHidden(page.locator('[data-testid="nav-overview"]')), "mobile: backdrop click closes the drawer");
    await page.click('[data-testid="nav-menu-button"]');
    await page.click('[data-testid="nav-approvals"]');
    await page.waitForURL(new RegExp(`/w/${w1}/approvals`), { timeout: 15000 });
    check(await becomesHidden(page.locator('[data-testid="nav-approvals"]')), "mobile: navigating closes the drawer");
    await page.click('[data-testid="nav-menu-button"]');
    check((await page.getAttribute('[data-testid="nav-approvals"]', "aria-current")) === "page", "mobile: active route is marked aria-current=page");
    check((await overflow()) <= 0, "mobile: no horizontal overflow with the drawer open");
    await phone.context.close();
    await other.context.close();
    await user.context.close();
  } catch (error) {
    failures += 1;
    console.log(`  FAIL - unexpected error: ${error.stack || error.message}`);
  } finally {
    await browser.close();
  }
  console.log(failures === 0 ? "Entry routing E2E passed." : `Entry routing E2E failed (${failures} failure(s)).`);
  process.exit(failures === 0 ? 0 : 1);
})();

async function signUpPhone(browser, user) {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const page = await context.newPage();
  await login(page, user.email);
  // This user now has exactly one workspace, so smart entry ends on /w/{id}; wait for that final hop before navigating.
  await page.waitForURL(WORKSPACE_HOME, { timeout: 20000 });
  await page.waitForLoadState("load");
  return { context, page };
}
