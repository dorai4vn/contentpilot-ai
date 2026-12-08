/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * Newsroom "Nguồn" filter lists the workspace's configured RSS sources (built-in + custom from list_sports_rss_sources),
 * not only the built-in catalogue, and filtering by a custom source's host works (LOCAL stack only, via scripts/e2e-local.sh).
 * Usage: BASE_URL=... LOCAL_DB_URL=... node tests/e2e/newsroom-sources.cjs
 */
const { execFileSync } = require("node:child_process");
const { chromium } = require("playwright");

const BASE_URL = process.env.BASE_URL, DB = process.env.LOCAL_DB_URL;
const LOCAL = /^(https?:\/\/|postgres(ql)?:\/\/[^@]*@)(localhost|127\.0\.0\.1)(:\d+)?(\/|$)/;
if (!BASE_URL || !DB || !LOCAL.test(BASE_URL) || !LOCAL.test(DB)) { console.error("BASE_URL and LOCAL_DB_URL must be local"); process.exit(2); }
const WS = "7c000000-0000-4000-8000-000000000001", PROJECT = "7c100000-0000-4000-8000-000000000001";
const sql = (q) => execFileSync("psql", [DB, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1"], { input: q, encoding: "utf8" }).trim();
const failures = [];
const check = (ok, what) => { console.log(`${ok ? "ok" : "FAIL"} - ${what}`); if (!ok) failures.push(what); };
const stamp = Date.now();
const fnv = (url) => { let h = 0x811c9dc5; for (let i = 0; i < url.length; i++) h = Math.imul(h ^ url.charCodeAt(i), 0x01000193) >>> 0; return h.toString(16).padStart(8, "0"); };

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  const email = `nsrc-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', "e2e-password-123");
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  sql(`set session_replication_role = replica; delete from contentpilot_private.sports_rss_sources where workspace_id='${WS}'; delete from public.sports_news_items where workspace_id='${WS}'; delete from public.sports_news_event_matches where workspace_id='${WS}'; delete from contentpilot_private.sports_automation_runs where workspace_id='${WS}'; delete from public.content_posts where workspace_id='${WS}'; delete from public.publishing_destinations where workspace_id='${WS}'; delete from public.content_projects where workspace_id='${WS}'; delete from public.workspace_members where workspace_id='${WS}'; delete from public.workspaces where id='${WS}';`);
  const uid = sql(`select id from auth.users where email='${email}'`);
  const custom = [["VnExpress QA", "https://vnexpress.net/rss/the-thao.rss"], ["Dân Trí QA", "https://dantri.com.vn/rss/the-thao.rss"]];
  sql(`select set_config('request.jwt.claims','{"sub":"${uid}","role":"authenticated"}',false), set_config('request.jwt.claim.sub','${uid}',false);
       insert into public.workspaces (id,name,created_by) values ('${WS}','QA Sources ${stamp}','${uid}');
       insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${uid}','owner') on conflict do nothing;
       insert into public.content_projects (id,workspace_id,name) values ('${PROJECT}','${WS}','Football HUB');
       insert into contentpilot_private.sports_rss_sources (workspace_id, project_id, kind, feed_key, name, url, status, created_by) values
         ${custom.map(([n, u]) => `('${WS}','${PROJECT}','custom','${fnv(u)}','${n}','${u}','active','${uid}')`).join(",")};
       set session_replication_role = replica;
       insert into public.sports_news_items (workspace_id, project_id, source_url, headline_key, score, created_at, assessment) values
         ('${WS}','${PROJECT}','https://vnexpress.net/qa-1.html','${"a".repeat(64)}',8,now(),'{"title":"Tin VnExpress QA"}'::jsonb),
         ('${WS}','${PROJECT}','https://bongda.com.vn/qa-2.htm','${"b".repeat(64)}',7,now(),'{"title":"Tin BongDa QA"}'::jsonb);`);

  const news = `${BASE_URL}/w/${WS}/news`;
  await page.goto(news); await page.waitForLoadState("networkidle");
  const options = await page.locator('select[name="source"] option').allInnerTexts();
  check(options.length === 1 + 5 + 2, `dropdown has "Tất cả" + 5 built-in hosts + 2 custom (${options.length}: ${options.join(" | ")})`);
  check(options.some((o) => o.includes("VnExpress QA (vnexpress.net)")) && options.some((o) => o.includes("Dân Trí QA (dantri.com.vn)")), "both custom sources are listed");
  check((await page.locator("tr.cp-trow").count()) === 2, "unfiltered list shows both items");
  await page.selectOption('select[name="source"]', "vnexpress.net");
  await page.click('form[role="search"] button[type="submit"]');
  await page.waitForURL(/source=vnexpress\.net/); await page.waitForLoadState("networkidle");
  check((await page.locator("tr.cp-trow").count()) === 1 && /VnExpress QA/.test(await page.locator("tr.cp-trow").innerText()), "filter by a custom source shows only its item");
  check((await page.getByText("không hợp lệ").count()) === 0, "custom source is not rejected as an invalid parameter");
  await browser.close();
  if (failures.length) { console.error(`FAILED: ${failures.length}\n- ${failures.join("\n- ")}`); process.exit(1); }
  console.log("Newsroom sources e2e passed");
})().catch((e) => { console.error(e); process.exit(1); });
