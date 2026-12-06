/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP02 Newsroom browser test against the LOCAL stack (scripts/e2e-local.sh): real sign-up, text-only list with zero image requests, filters, cross-workspace denial, and the (unused-by-UI) thumb endpoint still isolating tenants and after sign-out.
 * Usage: BASE_URL=http://127.0.0.1:3100 LOCAL_DB_URL=postgres://... node tests/e2e/newsroom.cjs
 * Optional: CHROMIUM_PATH (system Chromium) and SHOT_DIR (screenshots, desktop/mobile × light/dark).
 */
const { execFileSync } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { mkdirSync } = require("node:fs");
const { chromium } = require("playwright");
const { createFirstWorkspace } = require("./lib/workspace.cjs");

const BASE_URL = process.env.BASE_URL, DB = process.env.LOCAL_DB_URL, SHOT_DIR = process.env.SHOT_DIR;
if (!BASE_URL || !/^http:\/\/(127\.0\.0\.1|localhost)/.test(BASE_URL)) throw new Error("BASE_URL must be local");
if (!DB || !/@(127\.0\.0\.1|localhost)/.test(DB)) throw new Error("LOCAL_DB_URL must be local");
const sql = (q) => execFileSync("psql", [DB, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1"], { input: q, encoding: "utf8", maxBuffer: 1 << 26 }).trim();
const failures = [];
const check = (ok, what) => { console.log(`${ok ? "ok" : "FAIL"} - ${what}`); if (!ok) failures.push(what); };
const stamp = Date.now();

async function signUp(browser, label) {
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', `news-${label}-${stamp}@example.test`);
  await page.fill('input[name="password"]', "e2e-password-123");
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  const wid = await createFirstWorkspace(page, `Newsroom ${label}`);
  return { context, page, wid, errors };
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  const a = await signUp(browser, "a"), b = await signUp(browser, "b");
  const project = randomUUID(), png = await a.page.evaluate(async () => {
    const c = document.createElement("canvas"); c.width = 800; c.height = 600; const g = c.getContext("2d");
    g.fillStyle = "#1a7f4b"; g.fillRect(0, 0, 800, 600); g.fillStyle = "#fff"; g.fillRect(200, 150, 400, 300);
    return c.toDataURL("image/png").split(",")[1];
  });
  const posts = [], rows = [];
  for (let i = 0; i < 30; i++) {
    const id = randomUUID(); posts.push(`('${id}','${a.wid}','${project}','Bài ${i}','')`);
    rows.push(`('${a.wid}','${project}','https://tuoitre.vn/e2e-${i}.htm','${i.toString(16).padStart(64, "0")}',${5 + (i % 5)},'${id}',${i % 4 === 3 ? "null" : `'${png}'`},now() - ${i} * interval '90 minutes','{"title":"Tin bóng đá ${i}","reason":"Lý do ${i}","decision":"threshold_met","threshold":7,"rubricVersion":"sports-v2"}'::jsonb)`);
  }
  sql(`set session_replication_role = replica;
       insert into public.content_projects (id, workspace_id, name) values ('${project}','${a.wid}','Football HUB');
       insert into public.content_posts (id, workspace_id, project_id, title, body) values ${posts.join(",")};
       insert into public.sports_news_items (workspace_id, project_id, source_url, headline_key, score, post_id, image_base64, created_at, assessment) values ${rows.join(",")};`);

  const url = `${BASE_URL}/w/${a.wid}/news`;
  const imageRequests = [];
  a.page.on("request", (r) => { if (r.url().includes("/api/sports-news/")) imageRequests.push(r.url()); });
  await a.page.goto(url);
  await a.page.waitForSelector("tr.cp-trow");
  check((await a.page.locator("tr.cp-trow").count()) === 25, "page 1 shows 25 rows");
  // Text-only list: no image request of any kind may fire while loading and scrolling the list, though 3/4 of rows have stored photos.
  await a.page.waitForLoadState("networkidle");
  check((await a.page.locator("img").evaluateAll((els) => els.filter((e) => e.closest("table")).length)) === 0, "no <img> inside the list");
  check(imageRequests.length === 0, `zero /api/sports-news requests while loading the default list (${imageRequests.length})`);
  check((await a.page.locator("table.cp-table thead th").count()) === 6, "semantic table with 6 column headers");
  const heights = await a.page.locator("tr.cp-trow").evaluateAll((els) => els.map((e) => e.getBoundingClientRect().height));
  const sorted = [...heights].sort((x, y) => x - y);
  console.log(`row height px: min ${sorted[0]} median ${sorted[Math.floor(sorted.length / 2)]} max ${sorted[sorted.length - 1]}`);
  check(heights.filter((h) => h <= 48).length >= heights.length * 0.8, "typical desktop row <=48px");
  const overflow = await a.page.evaluate(() => document.documentElement.scrollWidth > document.documentElement.clientWidth);
  check(!overflow, "no horizontal overflow on desktop");
  check(a.errors.length === 0, "no page errors");

  // visible window + keyset pagination (Older / Newer) + filters in the URL
  check(await a.page.getByText("7 ngày gần nhất (từ").first().isVisible(), "the visible 7-day window is stated");
  check((await a.page.locator('input[name="min"], select[name="sort"]').count()) === 0, "no score filter / sort controls");
  const firstTitle = (await a.page.locator("tr.cp-trow h2").first().textContent()).trim();
  await a.page.getByRole("link", { name: /Cũ hơn/ }).click();
  await a.page.waitForURL(/cursor=o\./);
  check((await a.page.locator("tr.cp-trow").count()) === 5, "Older shows the remaining 5 rows");
  check((await a.page.getByRole("link", { name: /Cũ hơn/ }).count()) === 0, "no Older link on the last page");
  await a.page.getByRole("link", { name: /Mới hơn/ }).click();
  await a.page.waitForURL((u) => !/cursor=/.test(u.search) || /cursor=n\./.test(u.search));
  check((await a.page.locator("tr.cp-trow").count()) === 25 && (await a.page.locator("tr.cp-trow h2").first().textContent()).trim() === firstTitle, "Newer returns the same first page");
  await a.page.goto(`${url}?q=${encodeURIComponent("Tin bóng đá 7")}&days=30`);
  check((await a.page.locator("tr.cp-trow").count()) === 1, "search within a 30-day window");
  await a.page.goto(`${url}?days=90&cursor=garbage&status=bogus`);
  const notice = a.page.locator("p.cp-notice");
  // The page streams through a Suspense boundary (loading.tsx): right after goto() the content can still sit in a hidden `div#S:N` until React reveals it, so wait for the reveal; the assertions below are unchanged.
  await notice.first().waitFor({ state: "visible", timeout: 10000 }).catch(() => {});
  check((await notice.count()) === 1 && (await notice.isVisible()) && /days, status, cursor/.test(await notice.innerText()), "invalid params are reported, not trusted");
  check((await a.page.locator("tr.cp-trow").count()) === 25, "invalid params fall back to the default window");

  // cross-workspace denial
  const postId = sql(`select post_id from public.sports_news_items where workspace_id='${a.wid}' and has_image order by created_at desc limit 1`);
  const thumb = `${BASE_URL}/api/sports-news/thumb/${postId}`;
  const own = await a.context.request.get(thumb);
  check(own.status() === 200 && own.headers()["content-type"] === "image/jpeg", "member gets the thumbnail");
  check((await own.body()).length < 10000, `thumbnail is small (${(await own.body()).length} bytes)`);
  check(/no-cache/.test(own.headers()["cache-control"] ?? "") && !/max-age/.test(own.headers()["cache-control"] ?? ""), "cache policy requires revalidation");
  check((await b.context.request.get(thumb)).status() === 404, "member of ANOTHER workspace gets 404");
  check((await b.context.request.get(thumb, { headers: { "If-None-Match": own.headers().etag } })).status() === 404, "other workspace gets 404 even with a matching ETag");
  const other = await b.page.goto(`${url}`);
  check(other.status() !== 200 || !(await b.page.locator("tr.cp-trow").count()), "other workspace cannot read the Newsroom");

  // screenshots
  if (SHOT_DIR) {
    mkdirSync(SHOT_DIR, { recursive: true });
    for (const [vp, w, h] of [["desktop", 1280, 900], ["mobile", 390, 844]]) for (const scheme of ["light", "dark"]) {
      const ctx = await browser.newContext({ viewport: { width: w, height: h }, colorScheme: scheme, storageState: await a.context.storageState() });
      const p = await ctx.newPage(); await p.addInitScript((s) => localStorage.setItem("football-news-theme", s), scheme);
      await p.goto(url); await p.waitForSelector("tr.cp-trow");
      if (vp === "mobile") {
        // Whole page (app shell included) must fit at 390px; offenders are logged to make a failure diagnosable.
        const page = await p.evaluate(() => { const cw = document.documentElement.clientWidth; return { cw, sw: document.documentElement.scrollWidth, off: [...document.querySelectorAll("body *")].filter((e) => e.getBoundingClientRect().right > cw + 0.5).slice(0, 6).map((e) => `${e.tagName.toLowerCase()}.${String(e.className).slice(0, 40)} right=${e.getBoundingClientRect().right.toFixed(1)}`) }; });
        console.log(`mobile ${scheme}: clientWidth=${page.cw} scrollWidth=${page.sw} offenders=${JSON.stringify(page.off)}`);
        check(page.sw <= page.cw, `whole page has no horizontal overflow on mobile (${scheme})`);
        const fit = await p.evaluate(() => { const t = document.querySelector("table.cp-table"), r = t.getBoundingClientRect(); return { listRight: r.right, cw: document.documentElement.clientWidth, rows: [...t.querySelectorAll("tbody tr")].every((e) => e.scrollWidth <= e.clientWidth + 1 && e.getBoundingClientRect().right <= document.documentElement.clientWidth) }; });
        check(fit.listRight <= fit.cw && fit.rows, `list has no horizontal overflow on mobile (${scheme})`);
      }
      await p.locator(".cp-evidence summary").first().click();
      await p.screenshot({ path: `${SHOT_DIR}/newsroom-${vp}-${scheme}.png` });
      await ctx.close();
    }
  }

  // after sign-out the same cookies jar must not get the image (browser cache must revalidate, server must refuse)
  await a.page.goto(url); await a.page.waitForSelector("tr.cp-trow");
  const etag = own.headers().etag;
  await a.page.click('button:has-text("Đăng xuất")');
  await a.page.waitForURL(/\/login/, { timeout: 20000 });
  const after = await a.page.evaluate(async (u) => { const r = await fetch(u, { headers: { "If-None-Match": '"x"' } }); return r.status; }, `/api/sports-news/thumb/${postId}`);
  check(after === 404, "after sign-out the thumbnail URL returns 404");
  const reval = await a.page.evaluate(async ([u, e]) => (await fetch(u, { headers: { "If-None-Match": e } })).status, [`/api/sports-news/thumb/${postId}`, etag]);
  check(reval === 404, "after sign-out a conditional request is 404, not 304");
  const back = await a.page.goto(url);
  check(/\/login/.test(a.page.url()) || back.status() !== 200, "Newsroom requires login after sign-out");

  await browser.close();
  if (failures.length) { console.error(`FAILED: ${failures.length}`); process.exit(1); }
  console.log("Newsroom e2e passed");
})().catch((e) => { console.error(e); process.exit(1); });
