/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP03 Settings & HUB management in a real browser against a LOCAL app and a LOCAL, disposable Supabase stack.
 * Owner: create / edit / archive (with confirmation) a HUB, sidebar entry, detail page, active vs archived routes.
 * Member + foreign-workspace user: denial. Desktop/mobile x Light/Dark, long text overflow, keyboard focus.
 * Direct SQL is used only for memberships, to read stored state and to seed one legacy "Football" project.
 * REFUSES to run unless BASE_URL and LOCAL_DB_URL are localhost. No OpenAI, no RSS, no sends.
 *
 *   npm run test:e2e:local -- hub-management
 *   (or) BASE_URL=http://127.0.0.1:3100 LOCAL_DB_URL=postgresql://...@127.0.0.1:54322/postgres node tests/e2e/hub-management.cjs
 */
const { execFileSync } = require("node:child_process");
const playwright = require("playwright");
const { shown } = require("./lib/wait.cjs");
const { createFirstWorkspace } = require("./lib/workspace.cjs");

const BASE_URL = (process.env.BASE_URL || "http://localhost:3000").replace(/\/$/, "");
const DB_URL = process.env.LOCAL_DB_URL || "";
const SHOTS = process.env.SCREENSHOT_DIR || "";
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
const browserErrors = [];
const check = (ok, message) => {
  if (ok) console.log(`  ok - ${message}`);
  else { failures += 1; console.log(`  FAIL - ${message}`); }
};
const sql = (query) => execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-c", query], { encoding: "utf8" }).trim();
const q = (v) => `'${String(v).replace(/'/g, "''")}'`;
const tid = (id) => `[data-testid="${id}"]`;
const hasDark = (page) => page.evaluate(() => document.documentElement.classList.contains("dark"));
const noHorizontalOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1);

async function signUp(browser, label, options = {}) {
  const context = await browser.newContext({ timezoneId: "Asia/Ho_Chi_Minh", locale: "en-GB", ...options });
  const page = await context.newPage();
  page.on("pageerror", (e) => browserErrors.push(`${label}: ${e.message}`));
  page.on("console", (m) => { if (m.type() === "error") browserErrors.push(`${label}: ${m.text()}`); });
  const email = `hub-${label}-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', PASSWORD);
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  return { context, page, email, id: sql(`select id from auth.users where email = ${q(email)}`) };
}

(async () => {
  console.log(`HUB management E2E against ${BASE_URL}`);
  console.log(`Browser: ${BROWSER}`);
  const browser = await playwright[BROWSER].launch({ executablePath: BROWSER === "chromium" ? process.env.CHROMIUM_PATH || undefined : undefined });
  try {
    const owner = await signUp(browser, "owner", { viewport: { width: 1280, height: 900 } });
    const member = await signUp(browser, "member");
    const outsider = await signUp(browser, "outsider");
    const ws = await createFirstWorkspace(owner.page, `E2E HUB ${stamp}`);
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(ws)}, ${q(member.id)}, 'member')`);
    // A second, foreign workspace owned by the outsider (never visible to the owner/member).
    const foreignWs = await createFirstWorkspace(outsider.page, `E2E HUB foreign ${stamp}`);
    const settings = `${BASE_URL}/w/${ws}/settings`;

    console.log("1. Owner creates a HUB");
    await owner.page.goto(settings);
    check(await shown(owner.page.locator(tid("hub-management"))), "Settings shows 'Quản lý HUB'");
    check((await owner.page.locator(tid("hub-access-note")).textContent()).includes("chưa phải ranh giới phân quyền"), "access note is honest (workspace-level, HUB not a per-HUB boundary)");
    const longName = "HUB " + "Tennis-rất-dài ".repeat(6).trim(); // < 100 chars
    const longDesc = "Mô tả " + "rấtdàikhôngkhoảngtrắng".repeat(20);
    await owner.page.fill('[data-testid="hub-create-form"] input[name="name"]', longName);
    await owner.page.fill('[data-testid="hub-create-form"] input[name="slug"]', "tennis");
    await owner.page.fill('[data-testid="hub-create-form"] input[name="description"]', longDesc);
    await owner.page.click('[data-testid="hub-create-form"] button[type="submit"]');
    await owner.page.locator(tid("hub-item")).filter({ hasText: "tennis" }).first().waitFor({ timeout: 15000 });
    const row = sql(`select inert, status, (select count(*) from contentpilot_private.sports_automation_modes m where m.project_id = h.project_id),
                            (select count(*) from public.publishing_destinations d where d.workspace_id = h.workspace_id and d.name = h.name)
                     from public.hubs h where workspace_id = ${q(ws)} and slug = 'tennis'`);
    check(row === "t|active|0|0", `new HUB is inert/active with no automation row and no destination (db: ${row})`);
    // Duplicate slug => generic error, no DB leak.
    await owner.page.fill('[data-testid="hub-create-form"] input[name="name"]', "Tennis 2");
    await owner.page.fill('[data-testid="hub-create-form"] input[name="slug"]', "tennis");
    await owner.page.click('[data-testid="hub-create-form"] button[type="submit"]');
    check(await shown(owner.page.locator(tid("hub-create-error"))), "duplicate slug shows a generic error");
    check(!/duplicate key|violates|hubs_workspace/i.test((await owner.page.locator(tid("hub-create-error")).textContent()) ?? ""), "error does not leak DB text");

    console.log("2. Sidebar + detail");
    const hubId = sql(`select id from public.hubs where workspace_id = ${q(ws)} and slug = 'tennis'`);
    await owner.page.goto(`${BASE_URL}/w/${ws}`);
    check(await shown(owner.page.locator(tid(`nav-hub-${hubId}`))), "sidebar lists the new HUB");
    await owner.page.locator(tid(`nav-hub-${hubId}`)).click();
    await owner.page.waitForURL(new RegExp(`/hubs/${hubId}$`));
    const detail = (await owner.page.locator(tid("hub-inert-state")).textContent()) ?? "";
    check(/Off/.test(detail) && /Không kế thừa/.test(detail), "detail shows Off / no inherited credential (no fabricated KPI)");
    check(await noHorizontalOverflow(owner.page), "detail: no horizontal overflow with long text (desktop)");
    if (SHOTS) await owner.page.screenshot({ path: `${SHOTS}/hub-detail-desktop-light.png`, fullPage: true });

    console.log("3. Edit");
    await owner.page.goto(settings);
    const item = owner.page.locator(tid("hub-item")).filter({ hasText: "tennis" }).first();
    await item.locator(tid("hub-edit")).click();
    const editName = item.locator('[data-testid="hub-edit-form"] input[name="name"]');
    check(await shown(editName), "edit form opens");
    await editName.fill("Tennis Pro");
    await item.locator('[data-testid="hub-edit-form"] button[type="submit"]').click();
    await owner.page.locator(tid("hub-item")).filter({ hasText: "Tennis Pro" }).first().waitFor({ timeout: 15000 });
    check(sql(`select name from public.hubs where id = ${q(hubId)}`) === "Tennis Pro", "edit stored (hub)");
    check(sql(`select p.name from public.content_projects p join public.hubs h on (h.workspace_id, h.project_id) = (p.workspace_id, p.id) where h.id = ${q(hubId)}`) === "Tennis Pro", "edit kept 1-1 project name in sync");

    console.log("4. Keyboard / focus");
    const archiveBtn = owner.page.locator(tid("hub-item")).filter({ hasText: "Tennis Pro" }).first().locator(tid("hub-archive"));
    await archiveBtn.focus();
    check(await archiveBtn.evaluate((el) => el === document.activeElement), "archive button is focusable");
    await owner.page.keyboard.press("Enter");
    const confirm = owner.page.locator(tid("hub-archive-confirm"));
    check(await shown(confirm), "Enter on 'Lưu trữ' opens the confirmation (no archive yet)");
    check(sql(`select status from public.hubs where id = ${q(hubId)}`) === "active", "nothing archived before confirmation");
    await confirm.locator("button", { hasText: "Hủy" }).focus();
    await owner.page.keyboard.press("Enter");
    check((await confirm.count()) === 0, "keyboard Cancel closes the confirmation");

    console.log("5. Archive");
    await archiveBtn.click();
    await confirm.locator("button", { hasText: "Xác nhận lưu trữ" }).click();
    await owner.page.locator(tid("hub-item")).filter({ hasText: "Đã lưu trữ" }).first().waitFor({ timeout: 15000 });
    check(sql(`select status || (archived_at is not null) from public.hubs where id = ${q(hubId)}`) === "archivedtrue", "archived (row kept)");
    check(sql(`select count(*) from public.content_projects p join public.hubs h on (h.workspace_id, h.project_id) = (p.workspace_id, p.id) where h.id = ${q(hubId)} and p.archived_at is not null`) === "1", "project archived, not deleted");
    await owner.page.goto(`${BASE_URL}/w/${ws}`);
    check((await owner.page.locator(tid(`nav-hub-${hubId}`)).count()) === 0, "archived HUB leaves the sidebar");
    await owner.page.goto(`${BASE_URL}/w/${ws}/hubs/${hubId}`);
    check(await shown(owner.page.locator(tid("hub-archived"))), "Owner still opens the archived HUB route (read-only notice)");

    console.log("6. Roles and isolation");
    await member.page.goto(settings);
    check(await shown(member.page.locator(tid("hub-management"))), "member sees the registry");
    check((await member.page.locator(tid("hub-create-form")).count()) === 0 && (await member.page.locator(tid("hub-edit")).count()) === 0, "member has no create/edit/archive controls");
    await member.page.goto(`${BASE_URL}/w/${ws}/hubs/${hubId}`);
    check(await shown(member.page.locator("text=/404|could not be found|không tìm thấy/i")), "member gets 404 for the archived HUB");
    const direct = sql(`select count(*) from public.hubs where workspace_id = ${q(ws)}`);
    check(Number(direct) >= 1, "registry row exists for the workspace");
    await outsider.page.goto(`${BASE_URL}/w/${ws}/hubs/${hubId}`);
    check(await shown(outsider.page.locator("text=/404|could not be found|không tìm thấy/i")), "user of another workspace gets 404");
    await outsider.page.goto(`${BASE_URL}/w/${foreignWs}/hubs/${hubId}`);
    check(await shown(outsider.page.locator("text=/404|could not be found|không tìm thấy/i")), "own workspace + foreign hub id => 404 (composite lookup)");

    console.log("7. Responsive + theme (desktop/mobile x Light/Dark)");
    await owner.page.goto(settings);
    for (const [label, size] of [["desktop", { width: 1280, height: 900 }], ["mobile", { width: 390, height: 844 }]]) {
      await owner.page.setViewportSize(size);
      for (const theme of ["light", "dark"]) {
        await owner.page.goto(settings);
        await shown(owner.page.locator(tid("theme-control")));
        await owner.page.selectOption(tid("theme-control"), theme);
        check((await hasDark(owner.page)) === (theme === "dark"), `${label}/${theme}: theme applied`);
        check(await noHorizontalOverflow(owner.page), `${label}/${theme}: no horizontal overflow in Settings`);
        if (label === "mobile") {
          // The HUB sidebar entry is reached through the mobile drawer.
          await owner.page.locator(tid("nav-menu-button")).click();
          check(await shown(owner.page.locator(tid("nav-close"))), `mobile/${theme}: drawer opens (close control visible)`);
          const hubGroup = owner.page.locator(tid("nav-hubs"));
          check((await hubGroup.count()) === 0 || (await hubGroup.first().isVisible()), `mobile/${theme}: HUB group visible in the drawer when active HUBs exist`);
          await owner.page.locator(tid("nav-close")).click();
        }
        if (SHOTS) await owner.page.screenshot({ path: `${SHOTS}/hub-settings-${label}-${theme}.png`, fullPage: true });
      }
    }
    await owner.page.selectOption(tid("theme-control"), "system");

    check(browserErrors.length === 0, `no browser errors${browserErrors.length ? `: ${browserErrors.join(" | ")}` : ""}`);
  } catch (error) {
    failures += 1;
    console.log(`  FAIL - unexpected error: ${error.message}`);
  } finally {
    await browser.close();
  }
  console.log(failures === 0 ? "All HUB E2E checks passed." : `${failures} HUB E2E check(s) failed.`);
  process.exit(failures === 0 ? 0 : 1);
})();
