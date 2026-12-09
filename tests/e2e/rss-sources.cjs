/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP02 UI polish QC (LOCAL stack only, via scripts/e2e-local.sh): Overview RSS-count deep link, RSS Sources tab provenance
 * (configured vs observed health, unknown = dash), search + tab return, no RSS fetch / thumbnail requests, sidebar without the
 * redundant "Football HUB" label, "Review Score" row action, compact "Dedup Log", 390px / 1280 / 1440 widths, light + dark.
 * Needs the app started with SPORTS_NEWS_WORKSPACE_ID/_PROJECT_ID/_TELEGRAM_DESTINATION_ID (e2e-local.sh sets them).
 * Usage: BASE_URL=... LOCAL_DB_URL=... [SHOT_DIR=dir] node tests/e2e/rss-sources.cjs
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
const hex = (i) => i.toString(16).padStart(64, "0");

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await context.newPage();
  const errors = [], external = [], thumbs = [], feedFetches = [];
  page.on("pageerror", (e) => errors.push(e.message));
  page.on("request", (r) => {
    const u = r.url();
    if (/\/api\/sports-news\//.test(u)) thumbs.push(u);
    if (r.resourceType() === "image" && !u.startsWith(BASE_URL)) external.push(u);
    if (/\.rss(\?|$)|\/feed(\.rss)?(\?|$)/.test(u) && !u.startsWith(BASE_URL)) feedFetches.push(u);
  });
  const email = `rss-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', "e2e-password-123");
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  sql(`set session_replication_role = replica; delete from public.sports_news_items where workspace_id='${WS}'; delete from public.sports_news_event_matches where workspace_id='${WS}'; delete from contentpilot_private.sports_automation_runs where workspace_id='${WS}'; delete from public.content_posts where workspace_id='${WS}'; delete from public.publishing_destinations where workspace_id='${WS}'; delete from public.content_projects where workspace_id='${WS}'; delete from public.workspace_members where workspace_id='${WS}'; delete from public.workspaces where id='${WS}';`); // idempotent re-runs on the disposable local DB (fixed FN12 ids)
  const uid = sql(`select id from auth.users where email='${email}'`);
  sql(`select set_config('request.jwt.claims','{"sub":"${uid}","role":"authenticated"}',false), set_config('request.jwt.claim.sub','${uid}',false);
       insert into public.workspaces (id,name,created_by) values ('${WS}','QA Football ${stamp}','${uid}') on conflict do nothing;
       insert into public.workspace_members (workspace_id,user_id,role) values ('${WS}','${uid}','owner') on conflict do nothing;
       insert into public.content_projects (id,workspace_id,name) values ('${PROJECT}','${WS}','Football HUB') on conflict do nothing;
       insert into public.publishing_destinations (id,workspace_id,kind,name,target_ref) values ('${DEST}','${WS}','telegram','Kênh QA','-100123456789') on conflict do nothing;`);
  // Fixture: 12 news items (some with photos stored), 6 dedup decisions, one finished scan with 2 recorded feeds (index 0 ok, 1 failed).
  const rows = [], posts = [], matches = [];
  for (let i = 0; i < 12; i++) {
    const id = `7d000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
    posts.push(`('${id}','${WS}','${PROJECT}','Bài ${i}','')`);
    rows.push(`('${WS}','${PROJECT}','https://bongda.com.vn/qa-${i}.htm','${hex(i)}',${5 + (i % 5)},'${id}',now() - ${i} * interval '40 minutes','{"title":"Tin bóng đá QA ${i}","reason":"Lý do ${i}","decision":"threshold_met","threshold":7,"rubricVersion":"sports-v2"}'::jsonb)`);
  }
  // Production-like reasons: rows 0/2 carry three reasons each; row 4 has a long title.
  const REASONS = { 0: ["same_event_key", "same_team_pair", "date_within_window"], 2: ["same_team_pair", "date_within_window", "same_match_report"] };
  for (let i = 0; i < 6; i++) {
    const codes = REASONS[i] ?? [i % 2 ? "score_changed" : "same_event_key"];
    const reasons = JSON.stringify(codes.map((c, k) => ({ code: c, detail: `chi tiết ${i}.${k}` })));
    const title = i === 4 ? "Tiêu đề sự kiện QA số 4 rất dài: đội chủ nhà thắng ngược đối thủ truyền kiếp trong trận derby kịch tính cuối tuần, HLV nói về kế hoạch chuyển nhượng mùa hè" : `Tiêu đề sự kiện QA số ${i}: đội nhà thắng đậm trên sân khách`;
    matches.push(`('${WS}','${PROJECT}','https://bongda.com.vn/dup-${i}.htm','${hex(100 + i)}','${i % 2 ? "follow_up" : "duplicate"}','${hex(200 + i)}','${hex(300 + i)}','${reasons}'::jsonb,'${JSON.stringify({ matchedTitle: title, matchedSourceUrl: `https://bongda.com.vn/m-${i}.htm` })}'::jsonb, now() - ${i} * interval '30 minutes')`);
  }
  sql(`set session_replication_role = replica;
       insert into public.content_posts (id, workspace_id, project_id, title, body) values ${posts.join(",")};
       insert into public.sports_news_items (workspace_id, project_id, source_url, headline_key, score, post_id, created_at, assessment) values ${rows.join(",")};
       insert into public.sports_news_event_matches (workspace_id, project_id, source_url, headline_key, decision, event_key, matched_event_key, reasons, evidence, created_at) values ${matches.join(",")};
       with r as (insert into contentpilot_private.sports_automation_runs (workspace_id, project_id, kind, configured_mode, scan_seq, stage, started_at, finished_at, outcome)
         values ('${WS}','${PROJECT}','scan','off',1,'done', now() - interval '20 minutes', now() - interval '18 minutes','completed') returning id)
       insert into contentpilot_private.sports_automation_run_feeds (run_id, feed_index, state, duration_ms, accepted_count, failure_code)
         select id, 0, 'ok', 800, 3, null from r union all select id, 1, 'failed', 5000, null, 'timeout' from r;`);

  const home = `${BASE_URL}/w/${WS}`, news = `${home}/news`;

  // Overview: sr-only h1, no large duplicate heading, RSS count link -> Sources tab
  await page.goto(home); await page.waitForLoadState("networkidle");
  check((await page.locator("h1").count()) === 1 && /^Tổng quan$/.test((await page.locator("h1").innerText()).trim()), "Overview has exactly one h1 (ModuleHeader, Tổng quan)");
  check(await page.locator("h1").isVisible(), "Overview h1 is visible; CP02.2 hero tagline stays as non-H1 body");
  const count = page.locator('[data-testid="operations-overview"] a[href$="/news?tab=sources"]');
  const total = Number((await count.innerText()).match(/\d+/)?.[0]);
  check((await count.count()) === 1 && total > 0, `Overview RSS count is a link (${total} nguồn)`);
  await count.click();
  await page.waitForURL(/\/news\?tab=sources/);

  // Sidebar: no "Football HUB" sub-heading under Social Automation (workspace card keeps the name)
  const nav = page.locator("nav.football-navigation");
  check((await nav.getByText("Football HUB", { exact: true }).count()) === 0, "sidebar has no 'Football HUB' sub-heading");
  check((await nav.getByText("Social Automation", { exact: true }).count()) === 1, "'Social Automation' heading kept");

  // RSS Sources
  const table = page.locator('table[data-testid="rss-sources"]');
  await table.waitFor();
  check((await table.locator("tbody tr").count()) === total, `Sources rows == configured count (${total}), same as Overview`);
  check((await page.locator('nav[aria-label="Newsroom"] a[aria-current="page"]').innerText()) === "RSS Sources", "RSS Sources tab is current");
  const r0 = table.locator("tbody tr").nth(0), r1 = table.locator("tbody tr").nth(1), r2 = table.locator("tbody tr").nth(2);
  check(/OK/.test(await r0.locator("td").nth(2).innerText()) && (await r0.locator("td").nth(3).innerText()).trim() === "3", "recorded feed shows observed OK + accepted 3");
  check(/Failed/.test(await r1.locator("td").nth(2).innerText()) && (await r1.locator("td").nth(3).innerText()).trim() === "—", "failed feed shows Failed + dash accepted");
  check((await r2.locator("td").nth(2).innerText()).trim() === "—" && (await r2.locator("td").nth(3).innerText()).trim() === "—", "unrecorded feed health/accepted are dashes (not 'healthy')");
  check((await table.locator("td:nth-child(2)").allInnerTexts()).every((t) => t.trim() === "Configured"), "Configured column is separate from observed health");
  check(/Last scan: \d/.test(await page.locator(".cp-sources-bar").innerText()), "last scan time shown from recorded run");
  check((await page.locator("button:has-text('Quét ngay'), button:has-text('Thêm nguồn')").count()) === 0, "no unsupported 'Quét ngay'/'Thêm nguồn' controls");
  const rh = await table.locator("tbody tr").evaluateAll((els) => els.map((e) => e.getBoundingClientRect().height));
  console.log(`sources row height px: min ${Math.min(...rh)} max ${Math.max(...rh)}`);
  // search + return
  await page.fill('input[name="sq"]', "bongda.com");
  await page.press('input[name="sq"]', "Enter");
  await page.waitForURL(/sq=/);
  const filtered = await table.locator("tbody tr").count();
  check(filtered > 0 && filtered < total, `search narrows sources (${filtered}/${total})`);
  await page.fill('input[name="sq"]', "zzz-no-such-source");
  await page.press('input[name="sq"]', "Enter");
  await page.waitForURL(/sq=zzz/);
  check(/No source matches/.test(await page.locator(".football-empty").innerText()), "empty search state");
  await page.getByRole("navigation", { name: "Newsroom" }).getByRole("link", { name: "Newsroom", exact: true }).click();
  await page.waitForURL((u) => u.pathname.endsWith("/news") && !u.search.includes("tab="));
  check((await page.locator("tr.cp-trow").count()) === 12, "tab return shows the Newsroom list (12 fixture rows)");

  // Newsroom: Review Score + Dedup Log
  check((await page.locator("summary", { hasText: "Review Score" }).count()) === 12 && (await page.getByText("Bằng chứng", { exact: true }).count()) === 0, "every row action is 'Review Score'; old label gone");
  check((await page.locator('summary[aria-label^="Review Score:"]').count()) === 12, "accessible label updated");
  await page.locator(".cp-evidence summary").first().click();
  check(await page.locator(".cp-evidence[open]").first().isVisible(), "Review Score expands score/dedup evidence");
  check((await page.getByRole("heading", { name: "Dedup Log" }).count()) === 1 && (await page.getByText("Nhật ký trùng sự kiện").count()) === 0, "section renamed to 'Dedup Log'");
  check(await page.getByText("Không áp dụng bộ lọc Newsroom").isVisible(), "scope note visible");
  await page.evaluate(() => document.fonts.ready); // glyph widths are font-dependent: measure only after the (Vietnamese) Inter faces finished loading
  const dedup = page.locator("table.cp-dedup");
  check((await dedup.locator("tbody tr").count()) === 6 && (await dedup.locator("thead th").count()) === 4, "Dedup Log: semantic table, real rows only (6 fixture rows)");
  check(/Tiêu đề sự kiện QA số 0/.test(await dedup.locator("tbody tr").first().innerText()), "Dedup Log shows the real matched title");
  const tw = await dedup.locator("th").evaluateAll((els) => els.map((e) => Math.round(e.getBoundingClientRect().width)));
  console.log(`dedup column widths: ${tw.join("/")}`);
  check(Math.max(...rh) <= 48, `Sources desktop rows <=48px (max ${Math.max(...rh)})`);
  check(tw[2] === Math.max(...tw), "Dedup Log title column is the widest");
  const tot = tw.reduce((a, b) => a + b, 0), pct = tw.map((w) => Math.round((w / tot) * 100));
  console.log(`dedup column share %: ${pct.join("/")}`);
  check(pct[2] > pct[3] && pct[3] >= 30 && pct[3] <= 42 && pct[0] >= 10 && pct[0] <= 15 && pct[1] >= 7 && pct[1] <= 12, `Dedup Log balanced allocation time/decision/title/reason = ${pct.join("/")}% (target ~12/9/43/36)`);
  check(await dedup.locator(".cp-dedup-reason span[title]").first().evaluate((e) => !getComputedStyle(e).textDecorationLine.includes("underline")) && (await dedup.locator(".cp-dedup-reason span[title]").count()) > 0, "reason tooltips (title) kept, no dotted underline");
  const rowH = await dedup.locator("tbody tr").evaluateAll((els) => els.map((e) => Math.round(e.getBoundingClientRect().height)));
  console.log(`dedup row heights: ${rowH.join("/")}`);
  const reasonH = await dedup.locator(".cp-dedup-reason").evaluateAll((els) => els.map((e) => Math.round(e.getBoundingClientRect().height)));
  console.log(`dedup reason cell heights: ${reasonH.join("/")}`);
  check(reasonH[0] <= 40 && reasonH[2] <= 60, `three-reason cell: short set on one line (${reasonH[0]}px), longest set wraps to at most 2 lines (${reasonH[2]}px)`);
  check(rowH[0] <= 48 && rowH[2] <= 60, `multi-reason rows: 1 line ${rowH[0]}px, longest reason set 2 lines ${rowH[2]}px`);
  check(rowH[4] >= 36 && rowH[4] <= 80, `long-title row wraps readably (${rowH[4]}px)`);
  check(await dedup.locator("tbody tr").evaluateAll((els) => els.every((r) => [...r.querySelectorAll("td")].every((c) => c.scrollHeight <= c.clientHeight + 1 && c.scrollWidth <= c.clientWidth + 1))), "no clipped/hidden text in Dedup Log cells");
  const dtext = await dedup.innerText();
  check(dtext.includes("Trùng tin") && dtext.includes("Tin nối tiếp") && dtext.includes("Cùng thời điểm") && !dtext.includes("Bỏ qua (trùng sự kiện)") && !dtext.includes("date_within_window"), "Dedup Log labels: Trùng tin / Tin nối tiếp / Cùng thời điểm");
  const metrics = (sel) => page.locator(sel).first().evaluate((t) => { const c = (e) => getComputedStyle(e); const td = t.querySelector("tbody td"), th = t.querySelector("th"); return { fs: c(td).fontSize, lh: c(td).lineHeight, pad: c(td).paddingTop + "/" + c(td).paddingBottom, bt: c(td).borderBottomWidth, thfs: c(th).fontSize, thpad: c(th).paddingTop, rows: [...t.querySelectorAll("tbody tr")].map((r) => Math.round(r.getBoundingClientRect().height)) }; });
  const mN = await metrics("table.cp-table"), mD = await metrics("table.cp-dedup");
  console.log(`newsroom ${JSON.stringify(mN)}\ndedup ${JSON.stringify(mD)}`);
  check(["fs", "lh", "pad", "bt", "thfs", "thpad"].every((k) => mN[k] === mD[k]), "Newsroom and Dedup Log share font-size/line-height/padding/border");
  check(Math.min(...mD.rows) >= 36 && Math.max(...mD.rows.filter((_, k) => k !== 2 && k !== 4)) <= 48 && Math.min(...mN.rows) >= 36, `row density: dedup ${Math.min(...mD.rows)}-${Math.max(...mD.rows)}px, newsroom min ${Math.min(...mN.rows)}px`);
  const gap = await page.evaluate(() => { const a = document.querySelector('section[aria-label="Tin RSS"]').getBoundingClientRect(), b = document.querySelector('section[aria-label="Dedup Log"]').getBoundingClientRect(); return Math.round(b.top - a.bottom); });
  check(gap === 16, `tables separated by 16px (${gap})`);

  await page.waitForLoadState("networkidle");
  check(thumbs.length === 0, `zero /api/sports-news thumbnail requests across Overview/Sources/Newsroom (${thumbs.length})`);
  check(external.length === 0, `zero external image requests (${external.length})`);
  check(feedFetches.length === 0, "no browser RSS feed request");
  check(errors.length === 0, "no page errors");

  // Widths x themes, with full-page overflow check + screenshots
  if (SHOT_DIR) mkdirSync(SHOT_DIR, { recursive: true });
  const state = await context.storageState();
  for (const [vp, w, h] of [["390", 390, 844], ["1280", 1280, 900], ["1440", 1440, 900]]) for (const scheme of ["light", "dark"]) {
    const ctx = await browser.newContext({ viewport: { width: w, height: h }, colorScheme: scheme, storageState: state });
    const p = await ctx.newPage(); await p.addInitScript((s) => localStorage.setItem("football-news-theme", s), scheme);
    const shots = [];
    for (const [name, path] of [["overview", ""], ["sources", "/news?tab=sources"], ["newsroom", "/news"]]) {
      await p.goto(`${home}${path}`); await p.waitForLoadState("networkidle");
      const m = await p.evaluate(() => ({ cw: document.documentElement.clientWidth, sw: document.documentElement.scrollWidth, dark: document.documentElement.classList.contains("dark"),
        off: [...document.querySelectorAll("body *")].filter((e) => e.getBoundingClientRect().right > document.documentElement.clientWidth + 0.5 && !e.closest(".cp-dedup-wrap")).slice(0, 4).map((e) => `${e.tagName.toLowerCase()}.${String(e.className).slice(0, 30)}`) }));
      check(m.sw <= m.cw, `${name} ${vp}px ${scheme}: no horizontal overflow (scrollWidth ${m.sw} / clientWidth ${m.cw})${m.off.length ? " offenders " + m.off : ""}`);
      check(m.dark === (scheme === "dark"), `${name} ${vp}px ${scheme}: theme applied`);
      if (SHOT_DIR) { if (name === "newsroom") { await p.locator(".cp-evidence summary").first().click(); } await p.screenshot({ path: `${SHOT_DIR}/${name}-${vp}-${scheme}.png`, fullPage: true }); shots.push(name); }
    }
    await ctx.close();
  }
  check(thumbs.length === 0, "still zero thumbnail requests after all viewport passes");
  await browser.close();
  if (failures.length) { console.error(`FAILED: ${failures.length}\n- ${failures.join("\n- ")}`); process.exit(1); }
  console.log("RSS Sources / UI polish e2e passed");
})().catch((e) => { console.error(e); process.exit(1); });
