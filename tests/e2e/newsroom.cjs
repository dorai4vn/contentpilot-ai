/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP02 Newsroom browser test against the LOCAL stack (scripts/e2e-local.sh): real sign-up, real thumbnails from stored
 * photos, filters, cross-workspace denial, and thumbnail behaviour after sign-out (no cached image shown without auth).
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
  await a.page.goto(url);
  await a.page.waitForSelector(".cp-news-row");
  check((await a.page.locator(".cp-news-row").count()) === 25, "page 1 shows 25 rows");
  // Thumbnails are lazy: scroll every one into view, then wait until each has decoded (or failed).
  const thumbs = a.page.locator("img.cp-thumb");
  for (let i = 0; i < (await thumbs.count()); i++) await thumbs.nth(i).scrollIntoViewIfNeeded();
  await a.page.waitForFunction(() => [...document.querySelectorAll("img.cp-thumb")].every((e) => e.complete), null, { timeout: 15000 }).catch(() => {});
  const imgs = await thumbs.evaluateAll((els) => els.map((e) => [e.naturalWidth, e.naturalHeight]));
  check(imgs.length > 0 && imgs.every(([w, h]) => w === 96 && h === 96), `all ${imgs.length} thumbnails load (96x96 JPEG shown at 48px)`);
  check((await a.page.locator(".cp-noimg").count()) > 0 && (await a.page.locator(".cp-thumb-empty").count()) === 0, "rows without a stored photo show the compact honest indicator (no empty thumbnail box)");
  const heights = await a.page.locator(".cp-news-row").evaluateAll((els) => els.map((e) => e.getBoundingClientRect().height));
  console.log(`row height px: min ${Math.min(...heights)} max ${Math.max(...heights)}`);
  check(heights.filter((h) => h <= 110).length >= heights.length * 0.8, "typical collapsed desktop row is compact (<=110px incl. 2-line titles)");
  check(a.errors.length === 0, "no page errors");

  // visible window + keyset pagination (Older / Newer) + filters in the URL
  check(await a.page.getByText("7 ngày gần nhất (từ").first().isVisible(), "the visible 7-day window is stated");
  check((await a.page.locator('input[name="min"], select[name="sort"]').count()) === 0, "no score filter / sort controls");
  const firstTitle = (await a.page.locator(".cp-news-row h2").first().textContent()).trim();
  await a.page.getByRole("link", { name: /Cũ hơn/ }).click();
  await a.page.waitForURL(/cursor=o\./);
  check((await a.page.locator(".cp-news-row").count()) === 5, "Older shows the remaining 5 rows");
  check((await a.page.getByRole("link", { name: /Cũ hơn/ }).count()) === 0, "no Older link on the last page");
  await a.page.getByRole("link", { name: /Mới hơn/ }).click();
  await a.page.waitForURL((u) => !/cursor=/.test(u.search) || /cursor=n\./.test(u.search));
  check((await a.page.locator(".cp-news-row").count()) === 25 && (await a.page.locator(".cp-news-row h2").first().textContent()).trim() === firstTitle, "Newer returns the same first page");
  await a.page.goto(`${url}?q=${encodeURIComponent("Tin bóng đá 7")}&days=30`);
  check((await a.page.locator(".cp-news-row").count()) === 1, "search within a 30-day window");
  await a.page.goto(`${url}?days=90&cursor=garbage&status=bogus`);
  const notice = a.page.locator("p.cp-notice");
  check((await notice.count()) === 1 && (await notice.isVisible()) && /days, status, cursor/.test(await notice.innerText()), "invalid params are reported, not trusted");
  check((await a.page.locator(".cp-news-row").count()) === 25, "invalid params fall back to the default window");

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
  check(other.status() !== 200 || !(await b.page.locator(".cp-news-row").count()), "other workspace cannot read the Newsroom");

  // screenshots
  if (SHOT_DIR) {
    mkdirSync(SHOT_DIR, { recursive: true });
    for (const [vp, w, h] of [["desktop", 1280, 900], ["mobile", 390, 844]]) for (const scheme of ["light", "dark"]) {
      const ctx = await browser.newContext({ viewport: { width: w, height: h }, colorScheme: scheme, storageState: await a.context.storageState() });
      const p = await ctx.newPage(); await p.addInitScript((s) => localStorage.setItem("football-news-theme", s), scheme);
      await p.goto(url); await p.waitForSelector(".cp-news-row");
      const n = await p.locator("img.cp-thumb").count(); for (let i = 0; i < n; i++) await p.locator("img.cp-thumb").nth(i).scrollIntoViewIfNeeded();
      await p.waitForFunction(() => [...document.querySelectorAll("img.cp-thumb")].every((e) => e.complete), null, { timeout: 15000 }).catch(() => {});
      await p.evaluate(() => window.scrollTo(0, 0));
      await p.locator(".cp-evidence summary").first().click();
      await p.screenshot({ path: `${SHOT_DIR}/newsroom-${vp}-${scheme}.png` });
      await ctx.close();
    }
  }

  // after sign-out the same cookies jar must not get the image (browser cache must revalidate, server must refuse)
  await a.page.goto(url); await a.page.waitForSelector("img.cp-thumb");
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
