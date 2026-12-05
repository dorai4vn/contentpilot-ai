/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP02.1 RSS Source Management (LOCAL stack only, via scripts/e2e-local.sh). Exercises the Sources tab as an Owner: + Add Source,
 * URL/duplicate/SSRF-style rejections, edit, disable/enable (built-in + custom), archive (row kept), no manual scan control, no
 * browser request to any RSS host (no external fetch), mobile + dark rendering. RSS itself is never fetched here: scanning is
 * the scheduled worker's job and is covered by unit tests with mocked responses.
 * Usage: BASE_URL=... LOCAL_DB_URL=... [SHOT_DIR=dir] node tests/e2e/rss-source-management.cjs
 */
const { execFileSync } = require("node:child_process");
const { mkdirSync } = require("node:fs");
const { chromium } = require("playwright");

const BASE_URL = process.env.BASE_URL, DB = process.env.LOCAL_DB_URL, SHOT_DIR = process.env.SHOT_DIR;
const LOCAL = /^(https?:\/\/|postgres(ql)?:\/\/[^@]*@)(localhost|127\.0\.0\.1)(:\d+)?(\/|$)/;
if (!BASE_URL || !DB || !LOCAL.test(BASE_URL) || !LOCAL.test(DB)) { console.error("BASE_URL and LOCAL_DB_URL must be local"); process.exit(2); }
const WS = "7c000000-0000-4000-8000-000000000001", PROJECT = "7c100000-0000-4000-8000-000000000001", DEST = "7c600000-0000-4000-8000-000000000001";
const sql = (q) => execFileSync("psql", [DB, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1"], { input: q, encoding: "utf8" }).trim();
const failures = [];
const check = (ok, what) => { console.log(`${ok ? "ok" : "FAIL"} - ${what}`); if (!ok) failures.push(what); };
const stamp = Date.now();

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await context.newPage();
  const errors = [], rssRequests = [];
  page.on("pageerror", (e) => errors.push(e.message));
  page.on("console", (m) => { if (m.type() === "error") console.log(`console.error: ${m.text().slice(0, 300)}`); });
  page.on("framenavigated", (f) => { if (f === page.mainFrame()) console.log(`nav: ${f.url().replace(BASE_URL, "")}`); });
  page.on("request", (r) => { const u = r.url(); if (!u.startsWith(BASE_URL) && /\.(rss|xml)(\?|$)|\/feed/.test(u)) rssRequests.push(u); });
  const email = `rssm-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', "e2e-password-123");
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  sql(`set session_replication_role = replica; delete from contentpilot_private.sports_rss_sources where workspace_id='${WS}'; delete from contentpilot_private.sports_automation_runs where workspace_id='${WS}'; delete from public.publishing_destinations where workspace_id='${WS}'; delete from public.content_projects where workspace_id='${WS}'; delete from public.workspace_members where workspace_id='${WS}'; delete from public.workspaces where id='${WS}';`);
  const uid = sql(`select id from auth.users where email='${email}'`);
  sql(`select set_config('request.jwt.claims','{"sub":"${uid}","role":"authenticated"}',false), set_config('request.jwt.claim.sub','${uid}',false);
       insert into public.workspaces (id,name,created_by) values ('${WS}','QA Sources ${stamp}','${uid}') on conflict do nothing;
       insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${uid}','owner') on conflict do nothing;
       insert into public.content_projects (id,workspace_id,name) values ('${PROJECT}','${WS}','Football HUB') on conflict do nothing;
       insert into public.publishing_destinations (id,workspace_id,kind,name,target_ref) values ('${DEST}','${WS}','telegram','Kênh QA','-100123456789') on conflict do nothing;`);

  const url = `${BASE_URL}/w/${WS}/news?tab=sources`;
  const table = page.locator('table[data-testid="rss-sources"]');
  const notice = () => page.locator('[data-testid="source-notice"]');
  // Click, then wait until the page state (not a possibly repeated notice) shows the change.
  const act = async (locator, cond) => {
    await locator.click({ noWaitAfter: true });
    await page.waitForFunction(cond, null, { timeout: 20000 });
    await page.waitForLoadState("networkidle");
  };
  const open = async () => { await page.goto(url); await table.waitFor(); };
  // Overview "Nguồn RSS" row: "<enabled> bật / <configured> cấu hình (tối đa 20/lượt)" from the real configuration.
  const overviewCounts = async () => {
    await page.goto(`${BASE_URL}/w/${WS}`); await page.waitForLoadState("networkidle");
    const text = await page.locator('[data-testid="overview-system"] a[href$="/news?tab=sources"]').innerText();
    const m = text.match(/^(\d+) bật \/ (\d+) cấu hình \(tối đa 20\/lượt\)$/);
    return m ? `${m[1]}/${m[2]}` : `unparsed:${text}`;
  };
  const addForm = async (name, rssUrl) => {
    await page.waitForLoadState("networkidle");
    await page.locator("details.cp-add-source").evaluate((el) => { el.open = true; });
    const form = page.locator('form[aria-label="Add source"]');
    await form.locator('input[name="name"]').fill(name);
    await form.locator('input[name="url"]').evaluate((el, v) => { el.type = "text"; el.value = v; }, rssUrl); // bypass browser-side type=url so the SERVER validation is what is tested
    await page.evaluate(() => document.querySelectorAll('[data-testid="source-notice"]').forEach((el) => el.remove()));
    await form.locator('button[type="submit"]').click({ noWaitAfter: true });
    await page.locator('[data-testid="source-notice"]').waitFor({ timeout: 20000 });
    await page.waitForLoadState("networkidle");
  };
  await open();
  check((await table.locator("tbody tr").count()) === 11, "11 built-in feeds listed before any change");
  check((await page.getByRole("button", { name: /scan/i }).count()) === 0 && (await page.getByText(/quét ngay/i).count()) === 0, "no manual scan control");

  check((await overviewCounts()) === "11/11", "Overview: 11 enabled / 11 configured before any change");
  // Historical observation recorded by a past auto scan (builtin feed 0 only). Inserted as DB fixture; nothing is fetched.
  sql(`set session_replication_role = replica;
       with r as (insert into contentpilot_private.sports_automation_runs (workspace_id, project_id, kind, configured_mode, scan_seq, stage, started_at, finished_at, outcome)
         values ('${WS}','${PROJECT}','scan','off',1,'done', now() - interval '3 hours', now() - interval '179 minutes','completed') returning id)
       insert into contentpilot_private.sports_automation_run_feeds (run_id, feed_index, state, duration_ms, accepted_count) select id, 0, 'ok', 500, 3 from r;`);
  await open();
  await addForm("QA Blog", "http://blog.example.com/feed.xml");
  check(/Only https/.test(await notice().innerText()), "http URL rejected");
  await addForm("QA Blog", "https://127.0.0.1/feed.xml");
  check(/not allowed/.test(await notice().innerText()), "private IP URL rejected");
  await addForm("QA Blog", "https://user:pw@blog.example.com/feed.xml");
  check(/valid https URL/.test(await notice().innerText()), "URL with credentials rejected");
  await addForm("QA Blog", "https://bongda.com.vn/feed.rss");
  check(/already exists/.test(await notice().innerText()), "built-in URL rejected as duplicate");
  await addForm("QA Blog", "https://blog.example.com/feed.xml");
  check(/Source added/.test(await notice().innerText()), "valid https source added");
  check((await table.locator("tbody tr").count()) === 12 && (await table.locator('tr[data-kind="custom"]').innerText()).includes("QA Blog"), "12 rows: new custom source listed");
  await addForm("Again", "https://BLOG.example.com/feed.xml#x");
  check(/already exists/.test(await notice().innerText()), "same URL (case/fragment) rejected as duplicate");
  check(sql(`select count(*) from contentpilot_private.sports_rss_sources where workspace_id='${WS}'`) === "1", "database holds exactly one stored row (built-ins stay in code, no duplicates)");
  check((await table.locator('tr[data-kind="custom"] td').nth(2).innerText()).trim() === "—", "new source health is a dash until an auto scan observes it");

  const keyOf = () => sql(`select feed_key from contentpilot_private.sports_rss_sources where workspace_id='${WS}' and kind='custom' and status<>'archived'`);
  const key1 = keyOf();
  const shot = async (name) => { if (SHOT_DIR) { mkdirSync(SHOT_DIR, { recursive: true }); await page.screenshot({ path: `${SHOT_DIR}/${name}.png`, fullPage: true }); } };
  check((await overviewCounts()) === "12/12", "Overview: 12 enabled / 12 configured after Add");
  await shot("overview-12-desktop-light");
  const monitorLi = (key) => page.locator(`[data-testid="overview-monitor"] li[data-source="${key}"]`);
  check((await monitorLi(key1).count()) === 1 && (await monitorLi(key1).getAttribute("data-state")) === "not-recorded", "Live Monitor: old scan shows the new source as not recorded (no invented health)");
  check((await page.locator('[data-testid="overview-monitor"] li[data-state="ok"]').count()) === 1, "Live Monitor: only the one really observed feed is OK");
  await open();
  await shot("sources-custom-row-desktop-light");
  const custom = table.locator('tr[data-kind="custom"]');
  await page.waitForLoadState("networkidle");
  await custom.locator("details.cp-edit-source").evaluate((el) => { el.open = true; });
  await custom.locator('input[name="name"]').fill("QA Blog 2");
  await act(custom.locator('button:has-text("Save")'), () => document.querySelector('tr[data-kind="custom"]')?.textContent.includes("QA Blog 2"));
  check((await table.locator('tr[data-kind="custom"]').innerText()).includes("QA Blog 2"), "edit saves the new name");

  // A later auto scan observed the CURRENT url (key1) and recorded it (DB fixture, no fetch).
  sql(`set session_replication_role = replica;
       with r as (insert into contentpilot_private.sports_automation_runs (workspace_id, project_id, kind, configured_mode, scan_seq, stage, started_at, finished_at, outcome)
         values ('${WS}','${PROJECT}','scan','off',2,'done', now() - interval '1 hour', now() - interval '59 minutes','completed') returning id)
       insert into contentpilot_private.sports_automation_run_feeds (run_id, feed_index, state, duration_ms, accepted_count, feed_key) select id, 11, 'ok', 700, 5, '${key1}' from r;`);
  await open();
  check((await table.locator('tr[data-kind="custom"] td').nth(2).innerText()).trim() === "OK" && (await table.locator('tr[data-kind="custom"] td').nth(3).innerText()).trim() === "5", "custom source health OK / 5 accepted only because a recorded scan observed it");
  const version1 = Number(sql(`select version from contentpilot_private.sports_rss_sources where workspace_id='${WS}' and feed_key='${key1}'`));
  await page.locator('tr[data-kind="custom"] details.cp-edit-source').evaluate((el) => { el.open = true; });
  await page.locator('tr[data-kind="custom"] input[name="url"]').evaluate((el) => { el.value = "https://blog2.example.com/rss.xml"; });
  await act(page.locator('tr[data-kind="custom"] button:has-text("Save")'), () => document.querySelector('tr[data-kind="custom"] .cp-source-host')?.textContent.includes("blog2.example.com"));
  const key2 = keyOf();
  check(key2 !== key1 && /^[a-f0-9]{8}$/.test(key2), "edit URL: stable identity changes to a new key");
  check(Number(sql(`select version from contentpilot_private.sports_rss_sources where workspace_id='${WS}' and feed_key='${key2}'`)) === version1 + 1, "edit URL: version increased by 1");
  check(sql(`select count(*) from contentpilot_private.sports_rss_sources where workspace_id='${WS}' and (url='https://blog.example.com/feed.xml' or feed_key='${key1}')`) === "0", "edit URL: old URL / old key no longer stored or active");
  const hostText = await table.locator('tr[data-kind="custom"] .cp-source-host').innerText();
  check(hostText.includes("blog2.example.com") && (await table.locator('tr[data-source="' + key1 + '"]').count()) === 0, "edit URL: UI shows only the new host, no row for the old key");
  check((await table.locator('tr[data-kind="custom"] td').nth(2).innerText()).trim() === "—" && (await table.locator('tr[data-kind="custom"] td').nth(3).innerText()).trim() === "—", "edit URL: health is a dash for the new URL (old observation NOT carried over)");
  check((await overviewCounts()) === "12/12", "Overview: still 12/12 after URL edit");
  check((await monitorLi(key2).count()) === 1 && (await monitorLi(key2).getAttribute("data-state")) === "not-recorded", "Live Monitor: new key not recorded");
  const oldRow = monitorLi(key1);
  check((await oldRow.count()) === 1 && (await oldRow.getAttribute("data-state")) === "retired", "Live Monitor: the old observation stays visible as a retired source (history not relabelled as the new URL)");
  await open();

  await act(custom.locator('button:has-text("Disable")'), () => document.querySelector('tr[data-kind="custom"] td:nth-child(2)')?.textContent.trim() === "Disabled");
  check((await overviewCounts()) === "11/12", "Overview: 11 enabled / 12 configured after Disable");
  await open();
  check((await table.locator('tr[data-kind="custom"] td').nth(1).innerText()).trim() === "Disabled", "custom source disabled");
  await act(table.locator('tr[data-kind="custom"]').locator('button:has-text("Enable")'), () => document.querySelector('tr[data-kind="custom"] td:nth-child(2)')?.textContent.trim() === "Configured");
  check((await overviewCounts()) === "12/12", "Overview: 12/12 after re-Enable");
  await open();
  const builtin = table.locator('tr[data-kind="builtin"]').first();
  await act(builtin.locator('button:has-text("Disable")'), () => document.querySelector('tr[data-kind="builtin"] td:nth-child(2)')?.textContent.trim() === "Disabled");
  check((await table.locator('tr[data-kind="builtin"]').first().locator("td").nth(1).innerText()).trim() === "Disabled" && (await table.locator('tr[data-kind="builtin"]').count()) === 11, "a built-in can be disabled, still listed (11)");
  await act(table.locator('tr[data-kind="builtin"]').first().locator('button:has-text("Enable")'), () => [...document.querySelectorAll('tr[data-kind="builtin"] td:nth-child(2)')].every((e) => e.textContent.trim() === "Configured"));
  check((await table.locator('tr[data-kind="builtin"] td:nth-child(2)').allInnerTexts()).every((t) => t.trim() === "Configured"), "built-in re-enabled");

  await act(table.locator('tr[data-kind="custom"]').locator('button:has-text("Archive")'), () => document.querySelector('tr[data-kind="custom"] td:nth-child(2)')?.textContent.trim() === "Archived");
  check((await table.locator('tr[data-kind="custom"]').locator("td").nth(1).innerText()).trim() === "Archived", "custom source archived");
  check((await overviewCounts()) === "11/11", "Overview: 11/11 after Archive (archived is not configured)");
  await open();
  check(sql(`select count(*) from contentpilot_private.sports_rss_sources where workspace_id='${WS}' and status='archived' and archived_at is not null`) === "1", "archived row kept in the database (not deleted)");

  for (const [name, vp, scheme] of [["mobile-light", { width: 390, height: 844 }, "light"], ["desktop-dark", { width: 1280, height: 900 }, "dark"]]) {
    await page.setViewportSize(vp); await page.emulateMedia({ colorScheme: scheme }); await open();
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth > document.documentElement.clientWidth + 1);
    check(!overflow, `${name}: no horizontal overflow`);
    await shot(`sources-${name}`);
    await overviewCounts();
    check(!(await page.evaluate(() => document.documentElement.scrollWidth > document.documentElement.clientWidth + 1)), `${name}: Overview has no horizontal overflow`);
    await shot(`overview-${name}`);
  }
  check(rssRequests.length === 0, "browser made no request to any RSS/external feed");
  check(errors.length === 0, `no page errors${errors.length ? `: ${errors[0]}` : ""}`);
  sql(`delete from contentpilot_private.sports_rss_sources where workspace_id='${WS}'; delete from contentpilot_private.sports_automation_runs where workspace_id='${WS}'`); // leave the shared fixture workspace clean for other suites
  await browser.close();
  if (failures.length) { console.error(`${failures.length} check(s) failed`); process.exit(1); }
})().catch((e) => { console.error(e); process.exit(1); });
