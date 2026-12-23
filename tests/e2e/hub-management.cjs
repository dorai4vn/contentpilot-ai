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
const { execFileSync, spawnSync } = require("node:child_process");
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
const browserErrors = []; // genuine, unexplained problems (pageerror, unexplained console errors)
const pages = []; // [label, page] for failure screenshots
const diag = { requests: [], consoleErrors: [], failed: [], responses: [], expectedDenials: [], pageErrors: [] };
const CANCELLED = /abort|cancel|NS_BINDING_ABORTED|ERR_ABORTED/i;
const check = (ok, message) => {
  if (ok) console.log(`  ok - ${message}`);
  else { failures += 1; console.log(`  FAIL - ${message}`); }
};
const sql = (query) => execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-c", query], { encoding: "utf8" }).trim();
const q = (v) => `'${String(v).replace(/'/g, "''")}'`;
const tid = (id) => `[data-testid="${id}"]`;
const hasDark = (page) => page.evaluate(() => document.documentElement.classList.contains("dark"));
const noHorizontalOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1);

// Navigate to a URL that MUST be denied: verifies the target document response is 404 AND the denial UI is rendered,
// then registers that exact (actor, url) so only its own "Failed to load resource ... 404" console line is excused.
// Server-side denial evidence: the same visibility query as the app, run as the given user under RLS (authenticated role).
const rlsCount = (userId, query) => {
  // statements via stdin so psql prints every result regardless of server/client version (-c prints only the last on older psql)
  const script = `begin;\nset local role authenticated;\nselect set_config('request.jwt.claims', '{"sub":"${userId}","role":"authenticated"}', true);\n${query};\nrollback;\n`;
  const out = execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1"], { encoding: "utf8", input: script });
  return out.split("\n").filter((l) => /^\d+$/.test(l.trim())).pop();
};
// Credential table: `authenticated` intentionally has NO SELECT privilege, so the ONLY acceptable outcome is SQLSTATE 42501
// (insufficient_privilege). Unexpected success (rows or zero rows) or any other error => returns something else => check fails.
const rlsSqlState = (userId, query) => {
  const script = `begin;\nset local role authenticated;\nselect set_config('request.jwt.claims', '{"sub":"${userId}","role":"authenticated"}', true);\n${query};\nrollback;\n`;
  const r = spawnSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=sqlstate"], { encoding: "utf8", input: script });
  if (r.status === 0) return "success";
  const m = /ERROR:\s+([0-9A-Z]{5})/.exec(r.stderr || "");
  return m ? m[1] : `unparsed:${(r.stderr || "").slice(0, 80)}`;
};
const credentialsDenied = (userId, hubId) => rlsSqlState(userId, `select count(*) from public.channel_credentials where hub_id = ${q(hubId)}`) === "42501";
const DENIAL_UI = "text=/404|could not be found|không tìm thấy/i";
const LEAK_TESTIDS = ["hub-title", "hub-inert-state", "hub-archived", "hub-page"];

// Next.js App Router: notFound() before the response starts => HTTP 404; once the layout already streamed, the status stays 200
// and the not-found UI replaces the content (next docs: not-found.md, "Calling notFound() after streaming has started").
//  - default (strict): document status MUST be 404 (cross-workspace case).
//  - streamed200 = { sensitive, dbDenied }: 200 is accepted ONLY with ALL of: final URL is the target, not-found UI rendered,
//    no HUB title/detail/archived/sensitive text in DOM or HTML, and server-side RLS evidence that the row is invisible.
async function expectDenied(actor, label, url, message, streamed200 = null) {
  const response = await actor.page.goto(url);
  const status = response ? response.status() : 0;
  const rendered = await shown(actor.page.locator(DENIAL_UI));
  let ok = response !== null && rendered;
  let detail = `document status ${status}, denial rendered: ${rendered}`;
  if (status === 404) {
    // genuine HTTP 404
  } else if (streamed200 && status === 200) {
    const leaked = [];
    for (const id of LEAK_TESTIDS) if ((await actor.page.locator(tid(id)).count()) > 0) leaked.push(id);
    const html = await actor.page.content();
    for (const needle of streamed200.sensitive || []) if (html.includes(needle)) leaked.push(`text:${needle}`);
    const urlOk = actor.page.url() === url;
    const noindex = /<meta[^>]+name="robots"[^>]+noindex/i.test(html);
    const dbDenied = streamed200.dbDenied();
    detail += `; streamed not-found (200 after headers committed): url=${urlOk}, noindex=${noindex}, leaked=[${leaked.join(",")}], db/RLS denied=${dbDenied}`;
    ok = ok && urlOk && leaked.length === 0 && dbDenied;
  } else {
    ok = false;
  }
  check(ok, `${message} (${detail})`);
  diag.expectedDenials.push({ label, url, at: Date.now(), consumed: false });
}

// Parse the target of a WebKit "<url> due to access control checks" message. WebKit may print a full URL or a slash-host form
// ("/127.0.0.1:3100/w/<id>?_rsc=..."). The host:port MUST equal BASE_URL's host; the exact same-origin URL is reconstructed.
function parseAccessControlTarget(text) {
  const m = /([^\s"']+) due to access control checks/i.exec(text);
  if (!m) return "";
  const base = new URL(BASE_URL);
  const raw = m[1].replace(/^https?:/i, "").replace(/^\/+/, "");
  const slash = raw.indexOf("/");
  const hostPart = slash === -1 ? raw : raw.slice(0, slash);
  const rest = slash === -1 ? "/" : raw.slice(slash);
  if (hostPart.toLowerCase() !== base.host.toLowerCase()) return "";
  return `${base.origin}${rest}`;
}
const lifecycle = (target) => JSON.stringify({
  requests: diag.requests.filter((r) => r.url === target),
  responses: diag.responses.filter((r) => r.url === target).map((r) => ({ label: r.label, status: r.status, at: r.at })),
  failed: diag.failed.filter((f) => f.url === target).map((f) => ({ label: f.label, failure: f.failure, at: f.at })),
});

// Classify console errors at the end, against network evidence. Nothing is matched by a generic regex alone.
function classifyConsoleErrors() {
  const origin = new URL(BASE_URL).origin;
  // WebKit reports a cancelled same-origin RSC prefetch as a pageerror "<url> due to access control checks". Excused ONLY when that
  // exact request has a requestfailed abort/cancel event and no HTTP >= 400 response; everything else stays fatal.
  for (const e of diag.pageErrors) {
    const target = parseAccessControlTarget(e.text);
    if (target.startsWith(origin) && /[?&]_rsc=/.test(target)) {
      const cancelled = diag.failed.some((f) => f.label === e.label && f.url === target && CANCELLED.test(f.failure));
      const httpError = diag.responses.some((r) => r.label === e.label && r.url === target && r.status >= 400);
      if (cancelled && !httpError) { console.log(`  info - cancelled RSC request (pageerror, requestfailed abort) explained: ${e.label} ${target}`); continue; }
      browserErrors.push(`${e.label}: pageerror ${e.text} [NOT explained: cancelled=${cancelled}, httpError=${httpError}, failures=${JSON.stringify(diag.failed.filter((f) => f.url === target).map((f) => f.failure))}, pageerror at=${e.at}, lifecycle=${lifecycle(target)}]`);
      continue;
    }
    browserErrors.push(`${e.label}: pageerror ${e.text} [target not parsed as same-origin RSC request for ${BASE_URL}]`);
  }
  for (const e of diag.consoleErrors) {
    const describe = `${e.label}: ${e.text}${e.url ? ` [resource ${e.url}]` : ""}`;
    // (a) intentional denial: the browser's own resource line for the exact document URL, backed by a 404 navigation response, near the visit
    const denial = diag.expectedDenials.find((d) => !d.consumed && d.label === e.label && e.url === d.url && /404/.test(e.text) && /Failed to load resource/i.test(e.text)
      && diag.responses.some((r) => r.label === d.label && r.url === d.url && r.status === 404 && r.nav) && Math.abs(e.at - d.at) <= 30000);
    if (denial) { denial.consumed = true; console.log(`  info - expected document 404 explained: ${e.label} ${e.url}`); continue; }
    // (b) WebKit "due to access control checks" on a same-origin ?_rsc= prefetch: excused ONLY when that exact request has a
    // requestfailed event with a cancellation reason and no HTTP >= 400 response was received for it.
    const m = parseAccessControlTarget(e.text);
    const target = m || e.url;
    if (m && target.startsWith(origin) && /[?&]_rsc=/.test(target)) {
      const cancelled = diag.failed.some((f) => f.label === e.label && f.url === target && CANCELLED.test(f.failure));
      const httpError = diag.responses.some((r) => r.label === e.label && r.url === target && r.status >= 400);
      if (cancelled && !httpError) { console.log(`  info - cancelled RSC request (requestfailed abort) explained: ${e.label} ${target}`); continue; }
      browserErrors.push(`${describe} [NOT explained: cancelled=${cancelled}, httpError=${httpError}, failures=${JSON.stringify(diag.failed.filter((f) => f.url === target).map((f) => f.failure))}]`);
      continue;
    }
    browserErrors.push(describe);
  }
  for (const d of diag.expectedDenials) if (!d.consumed) console.log(`  info - denial ${d.label} ${d.url}: no matching console line (browser-specific)`);
  for (const f of diag.failed) if (!CANCELLED.test(f.failure)) browserErrors.push(`${f.label}: requestfailed ${f.url} (${f.failure})`);
  for (const r of diag.responses) if (r.status >= 500) browserErrors.push(`${r.label}: HTTP ${r.status} ${r.url}`);
}

async function signUp(browser, label, options = {}) {
  const context = await browser.newContext({ timezoneId: "Asia/Ho_Chi_Minh", locale: "en-GB", ...options });
  const page = await context.newPage();
  pages.push([label, page]);
  // Track in-flight RSC (?_rsc=) requests so deliberate full navigations wait for them to settle instead of cancelling them.
  const inflight = new Set();
  let lastRscActivity = Date.now();
  page.on("request", (r) => {
    if (/[?&]_rsc=/.test(r.url())) { inflight.add(r); lastRscActivity = Date.now(); }
    diag.requests.push({ label, url: r.url(), type: r.resourceType(), nav: r.isNavigationRequest(), at: Date.now() });
  });
  page.on("requestfinished", (r) => { inflight.delete(r); lastRscActivity = Date.now(); });
  page.on("requestfailed", (r) => { inflight.delete(r); lastRscActivity = Date.now(); });
  const realGoto = page.goto.bind(page);
  page.goto = async (url, opts) => {
    const deadline = Date.now() + 8000;
    // Quiet window: zero in-flight alone can race a scheduled-but-unsent prefetch, so also require no RSC request
    // start/finish/fail for 700ms before a deliberate full navigation.
    while ((inflight.size > 0 || Date.now() - lastRscActivity < 700) && Date.now() < deadline) await new Promise((res) => setTimeout(res, 100));
    return realGoto(url, opts);
  };
  page.on("pageerror", (e) => diag.pageErrors.push({ label, text: e.message, at: Date.now() }));
  page.on("console", (m) => { if (m.type() === "error") diag.consoleErrors.push({ label, text: m.text(), url: m.location().url || "", at: Date.now() }); });
  page.on("requestfailed", (r) => diag.failed.push({ label, url: r.url(), failure: r.failure()?.errorText || "", nav: r.isNavigationRequest(), at: Date.now() }));
  page.on("response", (r) => diag.responses.push({ label, url: r.url(), status: r.status(), nav: r.request().isNavigationRequest(), at: Date.now() }));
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
    const admin = await signUp(browser, "admin");
    const ws = await createFirstWorkspace(owner.page, `E2E HUB ${stamp}`);
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(ws)}, ${q(member.id)}, 'member')`);
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values (${q(ws)}, ${q(admin.id)}, 'admin')`);
    // A second, foreign workspace owned by the outsider (never visible to the owner/member).
    const foreignWs = await createFirstWorkspace(outsider.page, `E2E HUB foreign ${stamp}`);
    const settings = `${BASE_URL}/w/${ws}/settings`;
    const wsCounts = () => sql(`select (select count(*) from public.publishing_destinations where workspace_id = ${q(ws)}), (select count(*) from public.hubs where workspace_id = ${q(ws)})`);
    const before = wsCounts().split("|");

    console.log("1. Owner creates a HUB");
    await owner.page.goto(settings);
    check(await shown(owner.page.locator(tid("hub-management"))), "Settings shows 'Quản lý HUB'");
    check((await owner.page.locator(tid("hub-management")).locator("h2").first().textContent()) === "Quản lý HUB", "exact approved title 'Quản lý HUB'");
    check((await owner.page.locator(tid("hub-new-note")).textContent()) === "HUB mới chưa được cấu hình kênh và đăng bài tự động.", "exact approved new-HUB note");
    const accessNote = (await owner.page.locator(tid("hub-access-note")).textContent()) ?? "";
    check(accessNote.includes("Chủ sở hữu (Toàn quyền) quản lý mọi HUB") && accessNote.includes("chỉ quản lý kênh của HUB được Chủ sở hữu cấp quyền") && accessNote.includes("Football và Content Studio hiện có vẫn theo quyền của không gian làm việc"), "access note: per-HUB grants for CP04 data only; Football/Content Studio stay workspace-level (honest scope)");
    check((await owner.page.locator('[data-testid="hub-create-form"] input[name="name"]').getAttribute("placeholder")) === "Ví dụ: eSports, Showbiz, Phim ảnh", "approved name placeholder");
    check((await owner.page.locator('[data-testid="hub-create-form"] input[name="slug"]').getAttribute("placeholder")) === "Tự động tạo từ tên HUB", "approved slug placeholder (slug optional)");
    const longName = "HUB " + "Tennis-rất-dài ".repeat(6).trim(); // < 100 chars
    const longDesc = "Mô tả " + "rấtdàikhôngkhoảngtrắng".repeat(20);
    await owner.page.fill('[data-testid="hub-create-form"] input[name="name"]', longName);
    await owner.page.fill('[data-testid="hub-create-form"] input[name="slug"]', "tennis");
    await owner.page.fill('[data-testid="hub-create-form"] input[name="description"]', longDesc);
    await owner.page.click('[data-testid="hub-create-form"] button[type="submit"]');
    await owner.page.locator(tid("hub-item")).filter({ hasText: "tennis" }).first().waitFor({ timeout: 15000 });
    const row = sql(`select inert, status, (select count(*) from contentpilot_private.sports_automation_modes m where m.project_id = h.project_id),
                            0
                     from public.hubs h where workspace_id = ${q(ws)} and slug = 'tennis'`);
    check(row === "t|active|0|0", `new HUB is inert/active with no automation row (db: ${row})`);
    const after = wsCounts().split("|");
    check(after[0] === before[0], `workspace destination count unchanged by creating a HUB (${before[0]} -> ${after[0]})`);
    check(Number(after[1]) === Number(before[1]) + 1, `workspace HUB count grew by exactly 1 (${before[1]} -> ${after[1]})`);
    // Duplicate slug => generic error, no DB leak.
    await owner.page.fill('[data-testid="hub-create-form"] input[name="name"]', "Tennis 2");
    await owner.page.fill('[data-testid="hub-create-form"] input[name="slug"]', "tennis");
    await owner.page.click('[data-testid="hub-create-form"] button[type="submit"]');
    check(await shown(owner.page.locator(tid("hub-create-error"))), "duplicate slug shows a generic error");
    check(!/duplicate key|violates|hubs_workspace/i.test((await owner.page.locator(tid("hub-create-error")).textContent()) ?? ""), "error does not leak DB text");

    // A second HUB that stays ACTIVE for the whole run: active-member visibility and the real mobile drawer.
    await owner.page.fill('[data-testid="hub-create-form"] input[name="name"]', "Golf");
    await owner.page.fill('[data-testid="hub-create-form"] input[name="slug"]', "golf");
    await owner.page.click('[data-testid="hub-create-form"] button[type="submit"]');
    await owner.page.locator(tid("hub-item")).filter({ hasText: "golf" }).first().waitFor({ timeout: 15000 });
    const golfId = sql(`select id from public.hubs where workspace_id = ${q(ws)} and slug = 'golf'`);
    check(sql(`select count(*) from public.publishing_destinations where workspace_id = ${q(ws)}`) === before[0], "second HUB also created zero destinations (workspace delta)");

    console.log("2. Sidebar + detail");
    const hubId = sql(`select id from public.hubs where workspace_id = ${q(ws)} and slug = 'tennis'`);
    await owner.page.goto(`${BASE_URL}/w/${ws}`);
    check(await shown(owner.page.locator(tid(`nav-hub-${hubId}`))), "sidebar lists the new HUB");
    await owner.page.locator(tid(`nav-hub-${hubId}`)).click();
    await owner.page.waitForURL(new RegExp(`/hubs/${hubId}$`));
    const detail = (await owner.page.locator(tid("hub-inert-state")).textContent()) ?? "";
    check(/Đang hoạt động/.test(detail) && /Chưa bật/.test(detail) && !/\d+\s*(bài|kênh|%)/.test(detail), "detail shows 'Đang hoạt động' + Auto Post 'Chưa bật' (no fabricated KPI)");
    check(await noHorizontalOverflow(owner.page), "detail: no horizontal overflow with long text (desktop)");
    if (SHOTS) await owner.page.screenshot({ path: `${SHOTS}/hub-detail-desktop-light.png`, fullPage: true });

    await member.page.goto(settings);
    check(await shown(member.page.locator(`${tid("hub-item")}[data-hub-id="${hubId}"]`)), "active: member sees the active HUB in the registry");
    const activeResp = await member.page.goto(`${BASE_URL}/w/${ws}/hubs/${hubId}`);
    check(activeResp !== null && activeResp.status() === 200 && (await shown(member.page.locator(tid("hub-inert-state")))), "active: member opens the active HUB detail (200)");
    check(await shown(member.page.locator(tid(`nav-hub-${hubId}`))), "active: member sidebar lists the active HUB");

    console.log("3. Edit");
    await owner.page.goto(settings);
    const hubItem = (extra) => owner.page.locator(`${tid("hub-item")}[data-hub-id="${hubId}"]`).filter(extra ? { hasText: extra } : {}); // stable id: visible text changes while editing/archiving
    const item = hubItem();
    await item.locator(tid("hub-edit")).click();
    const editName = item.locator('[data-testid="hub-edit-form"] input[name="name"]');
    check(await shown(editName), "edit form opens");
    await editName.fill("Tennis Pro");
    await item.locator('[data-testid="hub-edit-form"] button[type="submit"]').click();
    await hubItem("Tennis Pro").waitFor({ timeout: 15000 });
    check(sql(`select name from public.hubs where id = ${q(hubId)}`) === "Tennis Pro", "edit stored (hub)");
    check(sql(`select p.name from public.content_projects p join public.hubs h on (h.workspace_id, h.project_id) = (p.workspace_id, p.id) where h.id = ${q(hubId)}`) === "Tennis Pro", "edit kept 1-1 project name in sync");

    console.log("4. Keyboard / focus");
    const archiveBtn = hubItem().locator(tid("hub-archive"));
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
    await hubItem("Đã lưu trữ").waitFor({ timeout: 15000 });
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
    await expectDenied(member, "member", `${BASE_URL}/w/${ws}/hubs/${hubId}`, "member gets a denial for the archived HUB", {
      sensitive: ["Tennis Pro", longName],
      dbDenied: () => rlsCount(member.id, `select count(*) from public.hubs where workspace_id = ${q(ws)} and id = ${q(hubId)}`) === "0",
    });
    const direct = sql(`select count(*) from public.hubs where workspace_id = ${q(ws)}`);
    check(Number(direct) >= 1, "registry row exists for the workspace");
    await expectDenied(outsider, "outsider", `${BASE_URL}/w/${ws}/hubs/${hubId}`, "user of another workspace gets 404");
    await expectDenied(outsider, "outsider", `${BASE_URL}/w/${foreignWs}/hubs/${hubId}`, "own workspace + foreign hub id => denied (composite lookup)", {
      sensitive: ["Tennis Pro", longName],
      dbDenied: () => rlsCount(outsider.id, `select count(*) from public.hubs where workspace_id = ${q(foreignWs)} and id = ${q(hubId)}`) === "0",
    });

    console.log("8. CP04 channels, groups, credentials, per-HUB access (dummy data; no platform call, no send)");
    const chUrl = `${BASE_URL}/w/${ws}/hubs/${golfId}/channels`;
    const archivedChUrl = `${BASE_URL}/w/${ws}/hubs/${hubId}/channels`;
    const DUMMY_TOKEN = `dummy-e2e-token-${stamp}-NOT-A-REAL-SECRET`;
    const destBefore = sql(`select count(*) from public.publishing_destinations where workspace_id = ${q(ws)}`);
    const channelCount = () => Number(sql(`select count(*) from public.social_channels where hub_id = ${q(golfId)}`));
    const until = async (fn, ms = 15000) => { const end = Date.now() + ms; while (Date.now() < end) { if (fn()) return true; await new Promise((r) => setTimeout(r, 250)); } return false; };
    const channelRow = (page, id) => page.locator(`${tid("channel-item")}[data-channel-id="${id}"]`);
    await owner.page.setViewportSize({ width: 1280, height: 900 });
    await owner.page.goto(settings);
    const golfItem = owner.page.locator(`${tid("hub-item")}[data-hub-id="${golfId}"]`);
    check(await shown(golfItem.locator("text=HUB đang hoạt động")) && (await golfItem.locator("text=Auto Post: chưa bật").count()) === 1, "HUB card: separate badges 'HUB đang hoạt động' and 'Auto Post: chưa bật'");
    check(!((await golfItem.textContent()) ?? "").includes("golf"), "HUB card does not show the slug");
    await golfItem.locator(tid("hub-channels-link")).click();
    await owner.page.waitForURL(new RegExp(`/hubs/${golfId}/channels$`));
    check(await shown(owner.page.locator(tid("channels-title"))), "owner opens the HUB channels page from Settings ('Kênh')");
    check(await shown(owner.page.locator(tid("channel-empty"))), "new HUB starts with no channels");
    check(await shown(owner.page.locator(tid("hub-access"))), "owner sees the HUB access manager");

    const addChannel = async (platform, name, target) => {
      const form = owner.page.locator(tid("channel-create-form"));
      await form.locator('select[name="platform"]').selectOption(platform);
      await form.locator('input[name="name"]').fill(name);
      await form.locator('input[name="targetRef"]').fill(target);
      await form.locator('button[type="submit"]').click();
    };
    await addChannel("telegram", "Kênh Tin nhanh", "12345");
    check(await shown(owner.page.locator('[role="alert"]', { hasText: "-100" })) && channelCount() === 0, "invalid Telegram target rejected by validation (nothing stored)");
    await addChannel("telegram", "Kênh Tin nhanh", "-1001234567890");
    await owner.page.locator(tid("channel-item")).filter({ hasText: "Kênh Tin nhanh" }).first().waitFor({ timeout: 15000 });
    await addChannel("discord", "Discord Chat", "123456789012345678");
    await owner.page.locator(tid("channel-item")).filter({ hasText: "Discord Chat" }).first().waitFor({ timeout: 15000 });
    await addChannel("facebook", "FB " + "Pagerấtdài".repeat(9), "1234567890");
    await owner.page.locator(tid("channel-item")).filter({ hasText: "Pagerấtdài" }).first().waitFor({ timeout: 15000 });
    check(channelCount() === 3, "3 channels created in the HUB (telegram, discord, facebook)");
    check(sql(`select count(*) from public.social_channels where hub_id = ${q(golfId)} and (enabled or status <> 'active' or credential_status <> 'none')`) === "0", "new channels are disabled (enabled=false), active, without credential");
    await addChannel("telegram", "Trùng", "-1001234567890");
    check(await shown(owner.page.locator('[role="alert"]', { hasText: "đã tồn tại" })) && channelCount() === 3, "duplicate channel => generic error, nothing stored");
    check(sql(`select count(*) from public.publishing_destinations where workspace_id = ${q(ws)}`) === destBefore, "channels created zero publishing_destinations (not wired to the publisher)");

    // Credential: dummy token, encrypted at rest, never shown again.
    const tgId = sql(`select id from public.social_channels where hub_id = ${q(golfId)} and platform = 'telegram'`);
    const tgRow = channelRow(owner.page, tgId);
    await tgRow.locator(tid("credential-open")).click();
    await tgRow.locator('input[name="token"]').fill(DUMMY_TOKEN);
    check((await tgRow.locator('input[name="token"]').getAttribute("type")) === "password", "token input is masked (type=password)");
    await tgRow.locator(`${tid("credential-form")} button[type="submit"]`).click();
    check(await shown(owner.page.locator("text=Đã lưu token")), "dummy token saved (success message)");
    const cred = sql(`select c.version || '|' || (c.ciphertext is not null) || '|' || (position(${q(DUMMY_TOKEN)} in c.ciphertext) = 0) || '|' || s.credential_status from public.channel_credentials c join public.social_channels s on s.id = c.channel_id where c.channel_id = ${q(tgId)}`);
    check(cred === "1|true|true|active", `credential stored as ciphertext (no plaintext), version 1, status active (db: ${cred})`);
    await owner.page.goto(chUrl);
    check(await shown(channelRow(owner.page, tgId).filter({ hasText: "đã lưu (v1)" })), "UI shows only 'đã lưu (v1)' for the token");
    check(!(await owner.page.content()).includes(DUMMY_TOKEN), "token is never rendered back into the page");
    // Rotate, then revoke.
    await channelRow(owner.page, tgId).locator(tid("credential-open")).click();
    await channelRow(owner.page, tgId).locator('input[name="token"]').fill(`${DUMMY_TOKEN}-rotated`);
    await channelRow(owner.page, tgId).locator(`${tid("credential-form")} button[type="submit"]`).click();
    await channelRow(owner.page, tgId).filter({ hasText: "đã lưu (v2)" }).waitFor({ timeout: 15000 });
    check(sql(`select version from public.channel_credentials where channel_id = ${q(tgId)}`) === "2", "rotation bumps the credential version to 2");
    await channelRow(owner.page, tgId).locator(tid("credential-revoke")).click();
    await channelRow(owner.page, tgId).filter({ hasText: "đã thu hồi" }).waitFor({ timeout: 15000 });
    check(sql(`select (ciphertext is null)::text || '|' || (revoked_at is not null)::text from public.channel_credentials where channel_id = ${q(tgId)}`) === "true|true", "revocation wipes the ciphertext and keeps the metadata row");
    // The health-check button is deliberately NOT clicked: it performs real GET requests to platform APIs (see CP04 doc, gaps).

    // Groups, filters, bulk, pagination.
    const grp = owner.page.locator(tid("group-create-form"));
    await grp.locator('input[name="name"]').fill("Nhóm Telegram");
    await grp.locator('select[name="platform"]').selectOption("telegram");
    await grp.locator('button[type="submit"]').click();
    await owner.page.locator(tid("group-list")).locator("text=Nhóm Telegram").first().waitFor({ timeout: 15000 });
    check(sql(`select count(*) from public.channel_groups where hub_id = ${q(golfId)} and platform = 'telegram'`) === "1", "group created");
    await owner.page.goto(chUrl);
    await channelRow(owner.page, tgId).locator('input[type="checkbox"]').check();
    await owner.page.locator(`${tid("channel-bulk")} select`).selectOption({ label: "Nhóm Telegram · Telegram" });
    await owner.page.locator(`${tid("channel-bulk")} button`, { hasText: "Thêm vào nhóm" }).click();
    check(await shown(owner.page.locator("text=Đã cập nhật 1 kênh trong nhóm")), "bulk: add 1 channel to group");
    check(sql(`select count(*) from public.channel_group_members where channel_id = ${q(tgId)}`) === "1", "group membership stored");
    // Rename a channel and a group; archive then restore the group (UI, no external call).
    await owner.page.goto(chUrl);
    await channelRow(owner.page, tgId).locator(tid("channel-rename-open")).click();
    await channelRow(owner.page, tgId).locator(`${tid("channel-rename-form")} input[name="name"]`).fill("Kênh Tin nhanh 2");
    await channelRow(owner.page, tgId).locator(`${tid("channel-rename-form")} button[type="submit"]`).click();
    await channelRow(owner.page, tgId).filter({ hasText: "Kênh Tin nhanh 2" }).waitFor({ timeout: 15000 });
    check(sql(`select name from public.social_channels where id = ${q(tgId)}`) === "Kênh Tin nhanh 2", "channel renamed via UI");
    const grpId = sql(`select id from public.channel_groups where hub_id = ${q(golfId)} and name = 'Nhóm Telegram'`);
    await owner.page.goto(`${chUrl}?group=${grpId}`);
    await owner.page.locator(tid("group-rename-open")).click();
    await owner.page.locator(`${tid("group-rename-form")} input[name="name"]`).fill("Nhóm Telegram 2");
    await owner.page.locator(`${tid("group-rename-form")} button[type="submit"]`).click();
    await owner.page.locator(tid("group-list")).locator("text=Nhóm Telegram 2").first().waitFor({ timeout: 15000 });
    check(sql(`select name from public.channel_groups where id = ${q(grpId)}`) === "Nhóm Telegram 2", "group renamed via UI");
    await owner.page.locator(tid("group-archive")).click();
    await owner.page.locator(tid("group-restore")).waitFor({ timeout: 15000 });
    check(sql(`select status from public.channel_groups where id = ${q(grpId)}`) === "archived", "group archived via UI (row kept)");
    await owner.page.locator(tid("group-restore")).click();
    await owner.page.locator(tid("group-archive")).waitFor({ timeout: 15000 });
    check(sql(`select status from public.channel_groups where id = ${q(grpId)}`) === "active", "group restored via UI");
    await owner.page.goto(chUrl);
    // A Discord channel cannot join a Telegram group (database rule): generic error, nothing stored.
    const dcId = sql(`select id from public.social_channels where hub_id = ${q(golfId)} and platform = 'discord'`);
    await owner.page.goto(chUrl);
    await channelRow(owner.page, dcId).locator('input[type="checkbox"]').check();
    await owner.page.locator(`${tid("channel-bulk")} select`).selectOption({ label: "Nhóm Telegram 2 · Telegram" });
    await owner.page.locator(`${tid("channel-bulk")} button`, { hasText: "Thêm vào nhóm" }).click();
    check(await shown(owner.page.locator(`${tid("channel-bulk")} [role="alert"]`)) && sql(`select count(*) from public.channel_group_members where channel_id = ${q(dcId)}`) === "0", "platform mismatch is refused (generic error, nothing stored)");
    await owner.page.goto(`${chUrl}?platform=discord`);
    check((await owner.page.locator(tid("channel-item")).count()) === 1 && await shown(owner.page.locator(tid("channel-item")).filter({ hasText: "Discord Chat" })), "platform filter shows only Discord");
    await owner.page.goto(`${chUrl}?platform=not-a-platform&page=-5&group=nope`);
    check(await shown(owner.page.locator(tid("channel-list"))), "tampered query params are ignored (no crash)");
    // Pagination: 21 more channels by SQL (local disposable DB), page size is 20.
    sql(`insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref) select ${q(ws)}, ${q(golfId)}, 'discord', 'Bulk ' || g, (900000 + g)::text from generate_series(1, 21) g`);
    await owner.page.goto(chUrl);
    check((await owner.page.locator(tid("channel-item")).count()) === 20 && await shown(owner.page.locator(tid("channel-next"))), "pagination: 20 per page with 'Trang sau'");
    // Select all on the CURRENT page only (20 of 24+), then toggle off.
    await owner.page.locator(tid("select-all")).click();
    check(await shown(owner.page.locator(`${tid("channel-bulk")} >> text=Đã chọn 20/100`)), "select-all selects only the current page (20)");
    await owner.page.locator(tid("select-all")).click();
    check(await shown(owner.page.locator(`${tid("channel-bulk")} >> text=Đã chọn 0/100`)), "select-all toggles off");
    await owner.page.locator(tid("channel-next")).click();
    await owner.page.waitForURL(/page=2/);
    check(await shown(owner.page.locator(tid("channel-item"))) && (await owner.page.locator(tid("channel-item")).count()) === channelCount() - 20, "page 2 lists the remainder");
    // Disposable fixture cleanup: CP08 seeds immutable channel-scope stops (restrict FK). One transaction; an error aborts it, so the trigger is never left disabled.
    sql(`begin;
      alter table public.cp08_stops disable trigger cp08_stops_no_delete;
      delete from public.cp08_stops where channel_id in (select id from public.social_channels where hub_id = ${q(golfId)} and name like 'Bulk %');
      alter table public.cp08_stops enable trigger cp08_stops_no_delete;
      delete from public.social_channels where hub_id = ${q(golfId)} and name like 'Bulk %';
      commit;`);
    // Bulk archive (rows are kept).
    await owner.page.goto(chUrl);
    await channelRow(owner.page, dcId).locator('input[type="checkbox"]').check();
    await owner.page.locator(`${tid("channel-bulk")} button`, { hasText: "Lưu trữ đã chọn" }).click();
    check(await until(() => sql(`select status from public.social_channels where id = ${q(dcId)}`) === "archived"), "bulk archive keeps the row (status archived)");

    // Per-HUB access: a plain member with no grant is denied (fail closed).
    await expectDenied(member, "member", chUrl, "member WITHOUT a grant gets a denial for the HUB channels page", {
      sensitive: ["Kênh Tin nhanh", "Discord Chat", "Pagerấtdài"],
      dbDenied: () => rlsCount(member.id, `select count(*) from public.social_channels where hub_id = ${q(golfId)}`) === "0" && credentialsDenied(member.id, golfId),
    });
    await member.page.goto(`${BASE_URL}/w/${ws}/hubs/${golfId}`);
    check((await member.page.locator(tid("hub-channels-link")).count()) === 0, "member without a grant sees no channels link on the HUB page");
    // Owner grants viewer.
    const allAccess = owner.page.locator(tid("access-item"));
    const accessItem = allAccess.filter({ hasText: member.email }); // the ordinary Member's row (identity = display name and/or email)
    const grantRole = () => sql(`select coalesce((select role::text from public.hub_members where hub_id = ${q(golfId)} and user_id = ${q(member.id)}), 'none')`);
    await owner.page.goto(chUrl);
    check((await allAccess.count()) === 2 && (await accessItem.count()) === 1 && (await allAccess.filter({ hasText: admin.email }).count()) === 1, "access manager lists exactly the workspace's Admin and Member (not the Owner), each identified by name/email");
    // Scope to the access manager's visible rows only: the Owner's own email may legitimately appear elsewhere (account menu).
    const accessTexts = (await allAccess.allTextContents()).join(" | ");
    const accessScopeText = (await owner.page.locator(tid("hub-access")).textContent()) || "";
    const rawIdLabel = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i;
    check(accessTexts.includes(member.email) && accessTexts.includes(admin.email) && !accessScopeText.includes(outsider.email) && !accessScopeText.includes(owner.email) && !rawIdLabel.test(accessScopeText), "identity is scoped to the access manager rows: Member/Admin emails shown to the Owner only, no foreign-workspace or Owner email in the list, no raw user id as a label");
    check((await accessItem.textContent())?.includes("Không có quyền") === true, "ungranted Member shows 'Không có quyền' (no grant)");
    await accessItem.locator("button", { hasText: "Chỉ xem" }).click();
    check(await until(() => grantRole() === "viewer"), "grant 'viewer' stored");
    await member.page.goto(chUrl);
    check(await shown(member.page.locator(tid("channel-list"))) && await shown(member.page.locator("text=Bạn chỉ có quyền xem kênh của HUB này")), "viewer reads the channel list with a read-only notice");
    check((await member.page.locator(tid("channel-create-form")).count()) === 0 && (await member.page.locator(tid("credential-open")).count()) === 0 && (await member.page.locator(tid("hub-access")).count()) === 0, "viewer: no create/credential/access controls");
    check(credentialsDenied(member.id, golfId), "viewer cannot read credentials: SELECT not granted to authenticated (SQLSTATE 42501)");
    check(!(await member.page.content()).includes(DUMMY_TOKEN), "viewer page does not contain any token");
    // The grant is HUB-specific: it does not open another HUB (here the archived Tennis HUB).
    await expectDenied(member, "member", archivedChUrl, "grant on one HUB does not extend to another HUB", {
      sensitive: ["Tennis Pro"],
      dbDenied: () => rlsCount(member.id, `select count(*) from public.social_channels where hub_id = ${q(hubId)}`) === "0",
    });
    // CP04.1: an ordinary Member can never be a channel manager (Owner-only grants, Admin may manage only explicitly assigned HUBs).
    await owner.page.goto(chUrl);
    check((await accessItem.locator("button", { hasText: "Quản lý kênh" }).count()) === 0, "Owner UI offers no 'Quản lý kênh' grant for an ordinary Member");
    // A pre-existing legacy manager grant of an ordinary Member is capped to read (data kept, no write access).
    sql(`update public.hub_members set role = 'manager' where hub_id = ${q(golfId)} and user_id = ${q(member.id)}`);
    await member.page.goto(chUrl);
    check(await shown(member.page.locator(tid("channel-list"))) && (await member.page.locator(tid("channel-create-form")).count()) === 0 && (await member.page.locator(tid("credential-open")).count()) === 0, "legacy manager grant of a Member stays read-only (no create / credential controls)");
    check((await member.page.locator(tid("hub-access")).count()) === 0, "Member never sees the HUB access manager");
    check(!(await shown(member.page.locator(tid(`nav-channels-${hubId}`)))), "Member sidebar has no Social Channels link for an ungranted HUB");
    sql(`update public.hub_members set role = 'viewer' where hub_id = ${q(golfId)} and user_id = ${q(member.id)}`);
    // Admin: without grant denied; with grant manages channels of that HUB only; never manages access.
    await expectDenied(admin, "admin", chUrl, "Admin WITHOUT a HUB grant is denied (narrowed)", {
      sensitive: ["Kênh Tin nhanh"],
      dbDenied: () => rlsCount(admin.id, `select count(*) from public.social_channels where hub_id = ${q(golfId)}`) === "0",
    });
    check((await admin.page.locator(tid(`nav-channels-${golfId}`)).count()) === 0, "Admin sidebar has no Social Channels link for an ungranted HUB");
    await owner.page.goto(chUrl);
    check(await shown(owner.page.locator(tid(`nav-channels-${golfId}`))), "Owner sidebar lists Social Channels for the active HUB");
    sql(`insert into public.hub_members (workspace_id, hub_id, user_id, role) values (${q(ws)}, ${q(golfId)}, ${q(admin.id)}, 'manager')`);
    await admin.page.goto(chUrl);
    check(await shown(admin.page.locator(tid("channel-create-form"))), "granted Admin manages channels of the assigned HUB");
    check((await admin.page.locator(tid("hub-access")).count()) === 0, "Admin cannot grant/revoke HUB access (Owner-only)");
    check(await shown(admin.page.locator(tid(`nav-channels-${golfId}`))), "granted Admin sidebar shows the authorized Social Channels link");
    check(rlsSqlState(admin.id, `select count(*) from public.channel_credentials where hub_id = ${q(golfId)}`) === "42501", "Admin cannot SELECT credential rows directly");
    sql(`delete from public.hub_members where hub_id = ${q(golfId)} and user_id = ${q(admin.id)}`);
    await expectDenied(admin, "admin", chUrl, "Admin denied again after the grant is removed", {
      sensitive: ["Kênh Tin nhanh"],
      dbDenied: () => rlsCount(admin.id, `select count(*) from public.social_channels where hub_id = ${q(golfId)}`) === "0" && credentialsDenied(admin.id, golfId),
    });
    // Revoke => denied again.
    await owner.page.goto(chUrl);
    await accessItem.locator("button", { hasText: "Thu hồi" }).click();
    check(await until(() => grantRole() === "none"), "revoke removes the grant");
    await expectDenied(member, "member", chUrl, "after revoke the member is denied again", {
      sensitive: ["Kênh Tin nhanh"],
      dbDenied: () => rlsCount(member.id, `select count(*) from public.social_channels where hub_id = ${q(golfId)}`) === "0",
    });
    // Cross-workspace and archived HUB.
    await expectDenied(outsider, "outsider", chUrl, "user of another workspace gets 404 for the channels page");
    await expectDenied(outsider, "outsider", `${BASE_URL}/w/${foreignWs}/hubs/${golfId}/channels`, "own workspace + foreign HUB id => channels denied", {
      sensitive: ["Kênh Tin nhanh"],
      dbDenied: () => rlsCount(outsider.id, `select count(*) from public.social_channels where hub_id = ${q(golfId)}`) === "0",
    });
    await expectDenied(owner, "owner", archivedChUrl, "even the Owner gets a denial for an ARCHIVED HUB's channels", {
      sensitive: ["Tennis Pro"],
      dbDenied: () => rlsCount(owner.id, `select count(*) from public.social_channels where hub_id = ${q(hubId)}`) === "0",
    });
    check(sql(`select count(*) from public.publishing_destinations where workspace_id = ${q(ws)}`) === destBefore, "CP04 flows still created zero publishing_destinations");

    console.log("8b. Channels page responsive + theme (desktop/mobile x Light/Dark)");
    for (const [label, size] of [["desktop", { width: 1280, height: 900 }], ["mobile", { width: 390, height: 844 }]]) {
      await owner.page.setViewportSize(size);
      for (const theme of ["light", "dark"]) {
        await owner.page.goto(settings);
        await shown(owner.page.locator(tid("theme-control")));
        await owner.page.selectOption(tid("theme-control"), theme);
        await owner.page.goto(chUrl);
        check(await shown(owner.page.locator(tid("channel-list"))), `${label}/${theme}: channels page renders`);
        check((await hasDark(owner.page)) === (theme === "dark"), `${label}/${theme}: theme persists on the channels page`);
        check(await noHorizontalOverflow(owner.page), `${label}/${theme}: no horizontal overflow on the channels page (long unbroken name)`);
        check(await owner.page.locator(`${tid("channel-create-form")} button[type="submit"]`).isVisible(), `${label}/${theme}: primary action visible`);
        if (SHOTS) await owner.page.screenshot({ path: `${SHOTS}/hub-channels-${label}-${theme}.png`, fullPage: true });
      }
    }
    await owner.page.goto(settings);
    await owner.page.selectOption(tid("theme-control"), "system");
    await owner.page.setViewportSize({ width: 1280, height: 900 });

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
          check(await shown(owner.page.locator(tid("nav-hubs"))), `mobile/${theme}: HUB group visible in the drawer`);
          check(await shown(owner.page.locator(tid(`nav-hub-${golfId}`))), `mobile/${theme}: active HUB link visible in the drawer`);
          check((await owner.page.locator(tid(`nav-hub-${hubId}`)).count()) === 0, `mobile/${theme}: archived HUB not in the drawer`);
          await owner.page.locator(tid("nav-close")).click();
        }
        if (SHOTS) await owner.page.screenshot({ path: `${SHOTS}/hub-settings-${label}-${theme}.png`, fullPage: true });
      }
    }
    await owner.page.selectOption(tid("theme-control"), "system");

    console.log("9. CP04.1 route selection / Off lock / roles on the actual Auto Post page (dummy credential, no network, no send)");
    // The app is started with fixed SPORTS_NEWS_* ids (scripts/e2e-local.sh); seed exactly that workspace/project/legacy destination.
    const FB_WS = "7c000000-0000-4000-8000-000000000001", FB_PROJECT = "7c100000-0000-4000-8000-000000000001", FB_DEST = "7c600000-0000-4000-8000-000000000001";
    const asOwnerSql = (stmt) => sql(`select set_config('request.jwt.claims','{"sub":"${owner.id}","role":"authenticated"}',true), set_config('request.jwt.claim.sub','${owner.id}',true); ${stmt}`);
    sql(`insert into public.workspaces (id,name,created_by) values ('${FB_WS}','E2E Football ${stamp}','${owner.id}') on conflict do nothing`);
    sql(`insert into public.workspace_members (workspace_id,user_id,role) values ('${FB_WS}','${owner.id}','owner'),('${FB_WS}','${admin.id}','admin'),('${FB_WS}','${member.id}','member') on conflict (workspace_id,user_id) do update set role = excluded.role`);
    asOwnerSql(`insert into public.content_projects (id,workspace_id,name) values ('${FB_PROJECT}','${FB_WS}','RSS bóng đá') on conflict do nothing`);
    asOwnerSql(`insert into public.publishing_destinations (id,workspace_id,kind,name,target_ref) values ('${FB_DEST}','${FB_WS}','telegram','Kênh cũ E2E','-100123456789') on conflict do nothing`);
    const fbHub = asOwnerSql(`select public.create_hub('${FB_WS}','Football E2E','football-e2e')`).split("\n").pop();
    const fbCh = asOwnerSql(`select public.create_channel('${FB_WS}','${fbHub}','telegram','Kênh Telegram E2E','-1001234567891')`).split("\n").pop();
    sql(`insert into public.channel_credentials (workspace_id, hub_id, channel_id, version, key_id, ciphertext) values ('${FB_WS}','${fbHub}','${fbCh}',1,'k1abcd','v1.k1abcd.' || repeat('S',22) || '.' || repeat('I',16) || '.' || repeat('T',22) || '.DUMMYDUMMYDUMMY')`);
    sql(`update public.social_channels set credential_status = 'active', credential_version = 1 where id = '${fbCh}'`);
    check(/^[0-9a-f-]{36}$/.test(fbHub) && /^[0-9a-f-]{36}$/.test(fbCh), "fixture: Football HUB + Telegram channel with a DUMMY credential created");
    const autoUrl = `${BASE_URL}/w/${FB_WS}/automation`;
    const routeRow = () => sql(`select coalesce((select route::text || ':' || coalesce(channel_id::text,'') from contentpilot_private.sports_delivery_routes where project_id = '${FB_PROJECT}'), 'legacy:')`);
    const modeNow = () => sql(`select coalesce((select mode::text from contentpilot_private.sports_automation_modes where project_id = '${FB_PROJECT}'), 'off')`);

    await owner.page.setViewportSize({ width: 1280, height: 900 });
    await owner.page.goto(autoUrl);
    check(await shown(owner.page.locator(tid("route-form"))), "Owner sees the route selection form");
    check(await owner.page.locator(`${tid("route-form")} select[name="channelId"]`).isEnabled(), "route selector is enabled while Off");
    check(routeRow() === "legacy:", "default route is legacy (unchanged)");
    await owner.page.selectOption(`${tid("route-form")} select[name="channelId"]`, fbCh);
    await Promise.all([owner.page.waitForURL(/status=route-dynamic/, { timeout: 15000 }), owner.page.click(`${tid("route-form")} button[value="dynamic"]`)]);
    check(routeRow() === `dynamic:${fbCh}` && modeNow() === "off", "Owner selected the dynamic channel while Off; automation stays Off");
    check(sql(`select count(*) from public.publishing_destinations where channel_id = '${fbCh}'`) === "1", "one stable channel destination (no new queue)");
    // Semi on the eligible dynamic route (activation guard satisfied by the dummy active credential).
    await owner.page.locator('input[name="mode"][value="semi"]').check();
    await Promise.all([owner.page.waitForURL(/status=mode-semi/, { timeout: 15000 }), owner.page.click(`${tid("mode-form")} button[type="submit"]`)]);
    check(modeNow() === "semi", "Semi activated on the dynamic route");
    check(!(await owner.page.locator(`${tid("route-form")} select[name="channelId"]`).isEnabled()) && !(await owner.page.locator(`${tid("route-form")} button[value="dynamic"]`).isEnabled()) && !(await owner.page.locator(`${tid("route-form")} button[value="legacy"]`).isEnabled()), "route controls are locked while Semi");
    // Direct RPC while not Off is refused by the database too (CP409), not just by the disabled controls.
    check(rlsSqlState(owner.id, `select public.set_sports_delivery_route('${FB_WS}','${FB_PROJECT}','legacy')`) !== "success", "route switch refused by the database while Semi");
    check(routeRow() === `dynamic:${fbCh}`, "route unchanged after the refused switch (no fallback)");
    // Auto on the same dynamic route: the route controls stay locked (not only in Semi), and the database still refuses the switch.
    await owner.page.locator('input[name="mode"][value="auto"]').check();
    await Promise.all([owner.page.waitForURL(/status=mode-auto/, { timeout: 15000 }), owner.page.click(`${tid("mode-form")} button[type="submit"]`)]);
    check(modeNow() === "auto", "Auto activated on the dynamic route (dummy credential, no send)");
    check(!(await owner.page.locator(`${tid("route-form")} select[name="channelId"]`).isEnabled()) && !(await owner.page.locator(`${tid("route-form")} button[value="dynamic"]`).isEnabled()) && !(await owner.page.locator(`${tid("route-form")} button[value="legacy"]`).isEnabled()), "route controls are locked while Auto");
    check(rlsSqlState(owner.id, `select public.set_sports_delivery_route('${FB_WS}','${FB_PROJECT}','legacy')`) !== "success" && routeRow() === `dynamic:${fbCh}`, "route switch refused by the database while Auto; route unchanged (no fallback)");
    // Unauthorized roles on the same page.
    await admin.page.goto(autoUrl);
    check((await admin.page.locator(tid("route-form")).count()) === 0 && await shown(admin.page.locator(tid("mode-form"))), "Admin: route controls absent (Owner-only), mode form present");
    await member.page.goto(autoUrl);
    check((await member.page.locator(tid("route-form")).count()) === 0 && (await member.page.locator(tid("mode-form")).count()) === 0, "Member: no route or mode controls");
    check(rlsSqlState(admin.id, `select public.set_sports_delivery_route('${FB_WS}','${FB_PROJECT}','legacy')`) === "42501" && rlsSqlState(member.id, `select public.set_sports_delivery_route('${FB_WS}','${FB_PROJECT}','legacy')`) === "42501", "direct RPC: Admin and Member denied the route switch (42501)");
    // Back to Off, then explicit rollback to legacy (no data lost).
    await owner.page.goto(autoUrl);
    await owner.page.locator('input[name="mode"][value="off"]').check();
    await Promise.all([owner.page.waitForURL(/status=mode-off/, { timeout: 15000 }), owner.page.click(`${tid("mode-form")} button[type="submit"]`)]);
    check(modeNow() === "off" && await owner.page.locator(`${tid("route-form")} select[name="channelId"]`).isEnabled(), "Off again: route controls unlock");
    await Promise.all([owner.page.waitForURL(/status=route-legacy/, { timeout: 15000 }), owner.page.click(`${tid("route-form")} button[value="legacy"]`)]);
    check(routeRow().startsWith("legacy:") && sql(`select count(*) from public.publishing_destinations where channel_id = '${fbCh}'`) === "1", "explicit rollback to legacy while Off; channel destination kept");
    // Select the channel again and leave the route dynamic + Off for the visual checks.
    await owner.page.selectOption(`${tid("route-form")} select[name="channelId"]`, fbCh);
    await Promise.all([owner.page.waitForURL(/status=route-dynamic/, { timeout: 15000 }), owner.page.click(`${tid("route-form")} button[value="dynamic"]`)]);

    // Sidebar: authorized Social Channels links only.
    sql(`insert into public.hub_members (workspace_id, hub_id, user_id, role) values ('${FB_WS}','${fbHub}','${admin.id}','manager') on conflict (hub_id,user_id) do update set role = 'manager'`);
    sql(`insert into public.hub_members (workspace_id, hub_id, user_id, role) values ('${FB_WS}','${fbHub}','${member.id}','viewer') on conflict (hub_id,user_id) do update set role = 'viewer'`);
    for (const [who, label] of [[owner, "Owner"], [admin, "granted Admin"], [member, "granted Member"]]) {
      await who.page.goto(`${BASE_URL}/w/${FB_WS}`);
      check(await shown(who.page.locator(tid(`nav-channels-${fbHub}`))), `${label}: sidebar shows the authorized Social Channels link`);
    }
    sql(`delete from public.hub_members where hub_id = '${fbHub}' and user_id = '${member.id}'`);
    await member.page.goto(`${BASE_URL}/w/${FB_WS}`);
    check((await member.page.locator(tid(`nav-channels-${fbHub}`)).count()) === 0, "Member without a grant: no Social Channels link");

    // desktop/mobile x Light/Dark/System on the route section.
    for (const [label, size] of [["desktop", { width: 1280, height: 900 }], ["mobile", { width: 390, height: 844 }]]) {
      await owner.page.setViewportSize(size);
      for (const theme of ["light", "dark", "system"]) {
        await owner.page.emulateMedia({ colorScheme: "dark" });
        await owner.page.goto(settings);
        await shown(owner.page.locator(tid("theme-control")));
        await owner.page.selectOption(tid("theme-control"), theme);
        await owner.page.goto(autoUrl);
        check(await shown(owner.page.locator(tid("route-form"))), `${label}/${theme}: route controls render`);
        check((await hasDark(owner.page)) === (theme !== "light"), `${label}/${theme}: theme applied (system follows the emulated dark scheme)`);
        check(await noHorizontalOverflow(owner.page), `${label}/${theme}: no horizontal overflow on Auto Post`);
        if (SHOTS) await owner.page.screenshot({ path: `${SHOTS}/autopost-route-${label}-${theme}.png`, fullPage: true });
      }
    }
    await owner.page.emulateMedia({ colorScheme: null });
    await owner.page.goto(settings);
    await owner.page.selectOption(tid("theme-control"), "system");
    // Leave the shared fixture inert: Off + legacy route.
    await owner.page.goto(autoUrl);
    await Promise.all([owner.page.waitForURL(/status=route-legacy/, { timeout: 15000 }), owner.page.click(`${tid("route-form")} button[value="legacy"]`)]);
    check(modeNow() === "off" && routeRow().startsWith("legacy:"), "fixture left Off on the legacy route");


    classifyConsoleErrors();
    check(browserErrors.length === 0, `no browser errors${browserErrors.length ? `: ${browserErrors.join(" | ")}` : ""}`);
  } catch (error) {
    failures += 1;
    console.log(`  FAIL - unexpected error: ${error.message}`);
    if (SHOTS) for (const [label, page] of pages) await page.screenshot({ path: `${SHOTS}/FAILURE-${BROWSER}-${label}.png`, fullPage: true }).catch(() => {});
    console.log(`  diag - console errors: ${JSON.stringify(diag.consoleErrors.map(({ label, text, url }) => ({ label, text, url })))}`);
    console.log(`  diag - failed requests: ${JSON.stringify(diag.failed)}`);
  } finally {
    await browser.close();
  }
  console.log(failures === 0 ? "All HUB E2E checks passed." : `${failures} HUB E2E check(s) failed.`);
  process.exit(failures === 0 ? 0 : 1);
})();
