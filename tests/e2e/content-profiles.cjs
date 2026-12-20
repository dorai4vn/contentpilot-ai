/* eslint-disable @typescript-eslint/no-require-imports */
/**
 * CP05 Content Profiles in a real browser against a LOCAL app and a LOCAL, disposable Supabase stack.
 * Owner: create / edit (new immutable revision) / history / brand assignment / effective preview / per-rule mandatory + disable /
 * "disable all" switch (with sensitive-topic system constraint) / restore defaults. Admin (HUB manager) and Member (viewer) roles,
 * HUB isolation, Light/Dark/System x desktop/mobile. Direct SQL is used only for memberships, HUB/channel fixtures and to read
 * stored state. REFUSES to run unless BASE_URL and LOCAL_DB_URL are localhost. No OpenAI, no RSS, no sends.
 *
 *   npm run test:e2e:local -- content-profiles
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
const diag = { pageErrors: [], consoleErrors: [], failed: [], responses: [] };
const CANCELLED = /abort|cancel|NS_BINDING_ABORTED|ERR_ABORTED/i;
// WebKit prints "<url> due to access control checks" (url may be a full URL or the slash-host form "/127.0.0.1:3100/path").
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
// A same-origin ?_rsc= request is excused ONLY when that exact request has a requestfailed abort/cancel and no HTTP >= 400 response.
function explainedRscCancel(label, text) {
  const target = parseAccessControlTarget(text);
  if (!target || !/[?&]_rsc=/.test(target)) return false;
  const cancelled = diag.failed.some((f) => f.label === label && f.url === target && CANCELLED.test(f.failure));
  const httpError = diag.responses.some((r) => r.label === label && r.url === target && r.status >= 400);
  return cancelled && !httpError;
}
function classifyBrowserErrors() {
  for (const e of diag.pageErrors) {
    if (explainedRscCancel(e.label, e.text)) continue;
    browserErrors.push(`${e.label}: pageerror ${e.text}`);
  }
  for (const e of diag.consoleErrors) {
    // Intentional denials (404 documents) log a generic "Failed to load resource" line; everything else is a real error.
    if (/Failed to load resource.*404/i.test(e.text) || explainedRscCancel(e.label, e.text)) continue;
    browserErrors.push(`${e.label}: ${e.text}`);
  }
  for (const f of diag.failed) if (!CANCELLED.test(f.failure)) browserErrors.push(`${f.label}: requestfailed ${f.url} (${f.failure})`);
  for (const r of diag.responses) if (r.status >= 500) browserErrors.push(`${r.label}: HTTP ${r.status} ${r.url}`);
}
const check = (ok, message) => {
  if (ok) console.log(`  ok - ${message}`);
  else { failures += 1; console.log(`  FAIL - ${message}`); }
};
const sql = (query) => execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-c", query], { encoding: "utf8" }).trim();
const q = (v) => `'${String(v).replace(/'/g, "''")}'`;
const tid = (id) => `[data-testid="${id}"]`;
const hasDark = (page) => page.evaluate(() => document.documentElement.classList.contains("dark"));
const noHorizontalOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1);
// HUB visibility exactly as the app sees it (RLS-backed function, run as the given user).
const hasHubAccess = (userId, ws, hub) => {
  const script = `begin;\nset local role authenticated;\nselect set_config('request.jwt.claims', '{"sub":"${userId}","role":"authenticated"}', true);\nselect public.has_hub_access(${q(ws)}, ${q(hub)}, 'viewer');\nrollback;\n`;
  const out = execFileSync("psql", [DB_URL, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1"], { encoding: "utf8", input: script });
  return out.split("\n").some((l) => l.trim() === "t");
};

async function signUp(browser, label, options = {}) {
  const context = await browser.newContext({ timezoneId: "Asia/Ho_Chi_Minh", locale: "en-GB", ...options });
  const page = await context.newPage();
  // Deliberate full navigations wait for in-flight Next RSC prefetches (?_rsc=) to settle instead of cancelling them (same lifecycle
  // pattern as hub-management.cjs). Nothing is suppressed here: errors are classified against network evidence at the end.
  const inflight = new Set();
  let lastRscActivity = Date.now();
  page.on("request", (r) => { if (/[?&]_rsc=/.test(r.url())) { inflight.add(r); lastRscActivity = Date.now(); } });
  page.on("requestfinished", (r) => { inflight.delete(r); lastRscActivity = Date.now(); });
  page.on("requestfailed", (r) => {
    inflight.delete(r); lastRscActivity = Date.now();
    diag.failed.push({ label, url: r.url(), failure: r.failure()?.errorText || "" });
  });
  page.on("response", (r) => diag.responses.push({ label, url: r.url(), status: r.status() }));
  const realGoto = page.goto.bind(page);
  page.goto = async (target, opts) => {
    const deadline = Date.now() + 8000;
    while ((inflight.size > 0 || Date.now() - lastRscActivity < 700) && Date.now() < deadline) await new Promise((res) => setTimeout(res, 100));
    return realGoto(target, opts);
  };
  page.on("pageerror", (e) => diag.pageErrors.push({ label, text: e.message }));
  page.on("console", (m) => { if (m.type() === "error") diag.consoleErrors.push({ label, text: m.text() }); });
  const email = `cp05-${label}-${stamp}@example.test`;
  await page.goto(`${BASE_URL}/signup`);
  await page.fill('input[name="email"]', email);
  await page.fill('input[name="password"]', PASSWORD);
  await page.click('button[type="submit"]');
  await page.waitForURL(/\/dashboard/, { timeout: 20000 });
  return { context, page, email, id: sql(`select id from auth.users where email = ${q(email)}`) };
}

// Collapsed-by-default panels (CP05 UX hotfix): expand through the real <summary> (keyboard-reachable), idempotent.
const openPanel = async (page, testId) => {
  const panel = page.locator(tid(testId));
  if (!(await panel.evaluate((el) => el.open))) await panel.locator("summary").click();
  await page.waitForFunction((id) => document.querySelector(`[data-testid="${id}"]`)?.open === true, testId);
};

const revisions = (profileId) => Number(sql(`select count(*) from public.content_profile_revisions where profile_id = ${q(profileId)}`));

(async () => {
  console.log(`CP05 Content Profiles E2E against ${BASE_URL} (${BROWSER})`);
  const browser = await playwright[BROWSER].launch({ executablePath: BROWSER === "chromium" ? process.env.CHROMIUM_PATH || undefined : undefined });
  try {
    const owner = await signUp(browser, "owner", { viewport: { width: 1280, height: 900 } });
    const admin = await signUp(browser, "admin");
    const adminNoGrant = await signUp(browser, "admin2");
    const member = await signUp(browser, "member");
    const op = owner.page;

    const ws = await createFirstWorkspace(op, `E2E CP05 ${stamp}`);
    sql(`insert into public.workspace_members (workspace_id, user_id, role) values
      (${q(ws)}, ${q(admin.id)}, 'admin'), (${q(ws)}, ${q(adminNoGrant.id)}, 'admin'), (${q(ws)}, ${q(member.id)}, 'member')`);
    const asOwnerSql = (stmt) => sql(`select set_config('request.jwt.claims','{"sub":"${owner.id}","role":"authenticated"}',true), set_config('request.jwt.claim.sub','${owner.id}',true); ${stmt}`);
    const hubA = asOwnerSql(`select public.create_hub(${q(ws)},'Football CP05','football-cp05')`).split("\n").pop();
    const hubB = asOwnerSql(`select public.create_hub(${q(ws)},'Other CP05','other-cp05')`).split("\n").pop();
    const chan = asOwnerSql(`select public.create_channel(${q(ws)},${q(hubA)},'telegram','Kênh Telegram CP05','-1001234567891')`).split("\n").pop();
    check([hubA, hubB, chan].every((v) => /^[0-9a-f-]{36}$/.test(v)), "fixture: two HUBs and a Telegram channel created");
    sql(`insert into public.hub_members (workspace_id, hub_id, user_id, role) values (${q(ws)}, ${q(hubA)}, ${q(admin.id)}, 'manager'), (${q(ws)}, ${q(hubA)}, ${q(member.id)}, 'viewer')`);
    const url = (hub, qs = "") => `${BASE_URL}/w/${ws}/hubs/${hub}/profiles${qs}`;

    // 1. Owner: page, system rules, create HUB + Platform + Brand + Channel profiles ------------------------------
    await op.goto(url(hubA));
    check(await shown(op.locator(tid("profiles-title"))), "Owner: Content Profiles page renders");
    check((await op.locator(tid("profiles-hub-context")).textContent())?.includes("Football CP05"), "page names the current HUB");
    check(!(await op.locator(tid("system-rules-panel")).evaluate((el) => el.open)) && !(await op.locator(tid("advanced-settings")).evaluate((el) => el.open)), "system rules + advanced settings are collapsed by default");
    check(!(await op.locator(tid("system-rule-sensitive_topic_no_emoji")).isVisible()), "collapsed: system rule details are hidden");
    check((await op.locator(tid("system-rules-summary")).textContent())?.includes("[U]"), "compact system-rules summary keeps the [U] unverified count");
    await op.locator(tid("system-rules-summary")).focus();
    await op.keyboard.press("Enter");
    check(await shown(op.locator(tid("system-rule-sensitive_topic_no_emoji"))), "keyboard Enter expands system rules (locked, separate from editorial rules)");
    check((await op.locator(`${tid("system-rule-facebook_permissions_unverified")} a[href^="https://developers.facebook.com"]`).count()) === 1 && (await op.locator(tid("system-rules")).textContent())?.includes("[U] Chưa xác minh"), "expanded: official source link and [U] retained");
    check((await op.locator(tid("hub-editorial-switch")).isVisible()) === false, "Owner master switch is hidden while advanced settings are collapsed");
    await openPanel(op, "advanced-settings");
    check(await shown(op.locator(tid("hub-editorial-switch"))), "Owner master switch is available after expanding advanced settings");

    const create = async (scope, fill) => {
      await op.goto(url(hubA, `?scope=${scope}`));
      await op.selectOption('[data-testid="profile-create-form"] select[name="scope"]', scope);
      await fill();
      await op.click(tid("profile-create-submit"));
      await op.locator('[data-testid="profile-create-form"] [role="status"]').waitFor({ timeout: 15000 }).catch(() => {});
    };
    await create("hub", async () => { await op.fill('[data-testid="profile-create-form"] input[name="name"]', "HUB chung"); });
    await create("platform", async () => {
      await op.selectOption('[data-testid="profile-create-form"] select[name="platform"]', "telegram");
      await op.fill('[data-testid="profile-create-form"] input[name="name"]', "Telegram preset");
    });
    await create("brand", async () => {
      await op.fill('[data-testid="profile-create-form"] input[name="brandKey"]', "acme-football");
      await op.fill('[data-testid="profile-create-form"] input[name="name"]', "Brand Acme");
    });
    await create("channel", async () => {
      await op.selectOption('[data-testid="profile-create-form"] select[name="channelId"]', chan);
      await op.fill('[data-testid="profile-create-form"] input[name="name"]', "Kênh Telegram profile");
    });
    const idOf = (scope) => sql(`select id from public.content_profiles where hub_id = ${q(hubA)} and scope = ${q(scope)} and status = 'active' limit 1`);
    const ids = { hub: idOf("hub"), platform: idOf("platform"), brand: idOf("brand"), channel: idOf("channel") };
    check(Object.values(ids).every((v) => /^[0-9a-f-]{36}$/.test(v)), "Owner created HUB, Platform, Brand and Channel profiles (database)");

    // 2. Edit => new immutable revision + history -------------------------------------------------------------------
    const platformUrl = url(hubA, `?scope=platform&profile=${ids.platform}`);
    await op.goto(platformUrl);
    const before = revisions(ids.platform);
    const revJson = (n) => sql(`select rules::text from public.content_profile_revisions where profile_id = ${q(ids.platform)} and revision = ${n}`);
    const originalRevisionJson = revJson(before);
    // The Telegram preset already uses tone "direct": the edit must switch to a genuinely different valid tone.
    check(JSON.parse(originalRevisionJson).fields.tone.value === "direct", "precondition: the Telegram preset revision starts with tone direct");
    await op.fill("#f_audience", "Fan bóng đá");
    await op.selectOption("#f_tone", "energetic");
    await op.click(tid("profile-save"));
    await op.locator(tid(`revision-${before + 1}`)).waitFor({ timeout: 15000 }).catch(() => {});
    check(revisions(ids.platform) === before + 1, "saving appended exactly one immutable revision");
    await op.goto(platformUrl);
    check(await shown(op.locator(tid("revision-history"))) && (await op.locator(tid(`revision-${before}`)).count()) === 1 && (await op.locator(tid(`revision-${before + 1}`)).count()) === 1, "history lists the old and new revisions");
    check(revJson(before) === originalRevisionJson, "the previous revision JSON is exactly unchanged (immutable history)");
    const newRules = JSON.parse(revJson(before + 1));
    check(newRules.fields.tone.value === "energetic" && newRules.fields.audience.value === "Fan bóng đá", "the new revision holds exactly the edited tone and audience");
    check(sql(`select count(*) from public.content_profile_revisions where profile_id = ${q(ids.platform)} and rules->'fields'->'tone'->>'value' = 'energetic'`) === "1", "only the new revision holds the edited tone");
    check(sql(`select current_revision from public.content_profiles where id = ${q(ids.platform)}`) === String(before + 1), "profile points at the new revision");

    // 3. Brand assignment + effective preview --------------------------------------------------------------------
    await op.goto(url(hubA));
    await op.fill(`${tid(`brand-form-${chan}`)} input[name="brandKey"]`, "acme-football");
    await op.click(`${tid(`brand-form-${chan}`)} button[type="submit"]`);
    await op.locator(`${tid(`brand-form-${chan}`)} [role="status"]`).waitFor({ timeout: 15000 }).catch(() => {});
    check(sql(`select count(*) from public.channel_brand_assignments where channel_id = ${q(chan)} and brand_key = 'acme-football'`) === "1", "brand assigned to the channel (database)");
    await op.goto(url(hubA, `?channel=${chan}`));
    check(await shown(op.locator(tid("preview-table"))), "effective preview renders for the channel");
    const meta = (await op.locator(tid("preview-meta")).textContent()) ?? "";
    check(/acme-football/.test(meta) && /HUB/.test(meta) && /Platform/.test(meta) && /Brand/.test(meta) && /Channel|Kênh/.test(meta), "preview shows the HUB → Platform → Brand → Channel ancestors and the brand");
    check((await op.locator(tid("preview-tone")).textContent())?.includes("energetic"), "preview resolves the edited Platform tone");

    // 4. Owner: mandatory / disable individual rule; narrower scope cannot override ------------------------------------
    await op.goto(url(hubA, `?scope=platform&profile=${ids.platform}`));
    await op.click(tid("toggle-mandatory-tone"));
    await op.waitForFunction((id) => document.querySelector(`[data-testid="rule-tone"] [data-testid="toggle-mandatory-tone"]`)?.textContent?.includes("Bỏ bắt buộc"), ids.platform, { timeout: 15000 }).catch(() => {});
    check(sql(`select (rules->'fields'->'tone'->>'mandatory')::boolean from public.content_profile_revisions where profile_id = ${q(ids.platform)} order by revision desc limit 1`) === "t", "Owner set the Platform tone mandatory (new revision)");
    await op.goto(url(hubA, `?channel=${chan}`));
    check((await op.locator(tid("preview-tone")).textContent())?.toLowerCase().includes("bắt buộc"), "preview marks the tone as mandatory");

    // 5. Admin (HUB manager) can edit ordinary fields but has no Owner controls ------------------------------------------
    const ap = admin.page;
    await ap.goto(url(hubA, `?scope=platform&profile=${ids.platform}`));
    check(await shown(ap.locator(tid("profile-editor"))), "Admin manager: opens the profile");
    check((await ap.locator(tid("hub-editorial-switch")).count()) === 0 && (await ap.locator(tid("toggle-mandatory-tone")).count()) === 0 && (await ap.locator(tid("restore-form")).count()) === 0, "Admin: no Owner-only switch / mandatory / restore controls");
    check(!(await ap.locator("#f_tone").isEnabled()), "Admin: a mandatory rule is locked in the editor");
    const adminBefore = revisions(ids.platform);
    await ap.fill("#f_audience", "Người hâm mộ (Admin)");
    await ap.click(tid("profile-save"));
    await ap.locator(tid(`revision-${adminBefore + 1}`)).waitFor({ timeout: 15000 }).catch(() => {});
    check(revisions(ids.platform) === adminBefore + 1, "Admin saved an ordinary field as a new revision");
    check(sql(`select rules->'fields'->'tone'->>'mandatory' from public.content_profile_revisions where profile_id = ${q(ids.platform)} order by revision desc limit 1`) === "true", "Admin edit kept the Owner's mandatory flag");

    // 6. Member (HUB viewer): read-only; ungranted users and the other HUB are isolated -------------------------------------
    const mp = member.page;
    await mp.goto(url(hubA, `?scope=platform&profile=${ids.platform}`));
    check(await shown(mp.locator(tid("profile-readonly"))) && (await mp.locator(tid("profile-save")).count()) === 0 && (await mp.locator(tid("profile-create-form")).count()) === 0, "Member (viewer): read-only, no save/create");
    const ungrantedAdminSees = hasHubAccess(adminNoGrant.id, ws, hubA);
    await adminNoGrant.page.goto(url(hubA));
    check(ungrantedAdminSees === (await adminNoGrant.page.locator(tid("hub-profiles-page")).count()) > 0, `Admin without a HUB grant: page visibility matches the HUB ACL (has_hub_access=${ungrantedAdminSees})`);
    await mp.goto(url(hubB));
    check((await mp.locator(tid("hub-profiles-page")).count()) === 0 && hasHubAccess(member.id, ws, hubB) === false, "Member: the other HUB's profiles are not accessible");
    await ap.goto(url(hubB));
    check((await ap.locator(tid("hub-profiles-page")).count()) === 0 && hasHubAccess(admin.id, ws, hubB) === false, "Admin granted only on HUB A: HUB B profiles are not accessible");
    await ap.goto(url(hubB, `?profile=${ids.platform}`));
    check((await ap.locator(tid("profile-detail")).count()) === 0, "a HUB A profile id cannot be opened through HUB B");
    check(sql(`select count(*) from public.content_profiles where hub_id = ${q(hubB)}`) === "0", "no profile leaked into HUB B");

    // 7. Owner "disable all" + sensitive topic keeps the system no-emoji constraint ------------------------------------------
    await op.goto(url(hubA));
    await openPanel(op, "advanced-settings");
    await op.check(tid("hub-editorial-confirm"));
    await op.click(tid("hub-editorial-submit"));
    await op.waitForFunction(() => document.querySelector('[data-testid="hub-editorial-state"]')?.textContent?.includes("TẮT"), null, { timeout: 15000 }).catch(() => {});
    await op.goto(url(hubA, `?channel=${chan}&sensitive=1`));
    check(await shown(op.locator(tid("preview-all-disabled"))), "preview states that all editorial rules are disabled");
    check(await shown(op.locator(tid("preview-system-emoji"))), "sensitive topic: explicit system no-emoji constraint shown while all editorial rules are disabled");
    check((await op.locator(tid("preview-tone")).textContent())?.toLowerCase().includes("tắt"), "editorial rule rows show the disabled-all state");
    await op.goto(url(hubA, `?channel=${chan}`));
    check((await op.locator(tid("preview-system-emoji")).count()) === 0, "non-sensitive: no system emoji constraint shown");
    // Restore ALL: previous per-rule state (mandatory tone) is back.
    await op.goto(url(hubA));
    await openPanel(op, "advanced-settings");
    await op.click(tid("hub-editorial-submit"));
    await op.waitForFunction(() => !document.querySelector('[data-testid="hub-editorial-state"]')?.textContent?.includes("TẤT CẢ"), null, { timeout: 15000 }).catch(() => {});
    await op.goto(url(hubA, `?channel=${chan}`));
    check((await op.locator(tid("preview-tone")).textContent())?.toLowerCase().includes("bắt buộc"), "turning all back on restores the per-rule mandatory state");

    // 8. Owner: restore defaults (new revision; history kept) -----------------------------------------------------------------
    await op.goto(url(hubA, `?scope=platform&profile=${ids.platform}`));
    const preRestore = revisions(ids.platform);
    await op.check(`${tid("restore-form")} input[name="confirm"]`);
    await op.click(tid("restore-submit"));
    await op.locator(tid(`revision-${preRestore + 1}`)).waitFor({ timeout: 15000 }).catch(() => {});
    check(revisions(ids.platform) === preRestore + 1, "restore defaults appended a revision (history kept)");
    check(sql(`select coalesce(rules->'fields'->'tone'->>'mandatory','false') from public.content_profile_revisions where profile_id = ${q(ids.platform)} order by revision desc limit 1`) === "false", "restored revision has no mandatory flag");

    // 8b. Unified ModuleHeader: same H1 size/weight, icon box, breadcrumb and left gutter on every module (desktop/tablet/mobile) -------
    // Deterministic readiness: Next streams the real page inside a hidden <div> until the Suspense swap runs, so a bare
    // querySelector can hit a hidden (0x0) header. Wait for a VISIBLE header + H1, then measure only that visible header.
    const measureHeader = async (page) => {
      await page.waitForSelector('[data-testid="module-header"] h1', { state: "visible", timeout: 20000 });
      return page.evaluate(() => {
        const visible = (el) => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
        const header = [...document.querySelectorAll('[data-testid="module-header"]')].find(visible);
        const main = document.querySelector("#main-content");
        if (!header || !main) return null;
        const h1s = [...document.querySelectorAll("h1")].filter(visible);
        const h1 = header.querySelector("h1");
        const icon = header.querySelector('[data-testid="module-icon"]');
        const crumb = header.querySelector('[data-testid="module-breadcrumb"]');
        if (!h1 || !icon) return null;
        const cs = getComputedStyle(h1);
        const ib = icon.getBoundingClientRect();
        const svg = icon.querySelector("svg")?.getBoundingClientRect();
        const bc = crumb ? getComputedStyle(crumb.querySelector("ol")) : null;
        const hubLinks = [...document.querySelectorAll('[data-testid$="hub-context"]')];
        return { h1Text: h1.textContent.trim(), radius: getComputedStyle(icon).borderTopLeftRadius, svgW: svg ? Math.round(svg.width) : 0, crumbSize: bc?.fontSize ?? null, crumbWeight: bc?.fontWeight ?? null,
          crumbs: crumb ? [...crumb.querySelectorAll("li")].map((li) => li.textContent.trim()) : null, crumbHrefs: crumb ? [...crumb.querySelectorAll("a")].map((a) => a.getAttribute("href")) : null,
          textGap: Math.round(h1.getBoundingClientRect().left - ib.right), titleFamily: cs.fontFamily, h1Count: h1s.length, fontSize: cs.fontSize, fontWeight: cs.fontWeight, iconW: Math.round(ib.width), iconH: Math.round(ib.height),
          crumbLabel: crumb?.getAttribute("aria-label") ?? null, hubCrumbLinks: hubLinks.filter((a) => crumb?.contains(a)).length, hubLinesOutsideCrumb: hubLinks.filter((a) => !crumb?.contains(a)).length,
          gutter: Math.round(header.getBoundingClientRect().left - main.getBoundingClientRect().left), left: Math.round(header.getBoundingClientRect().left), overflow: document.documentElement.scrollWidth - window.innerWidth };
      });
    };
    // [name, url, canonical H1, expected breadcrumb labels (null = global module), HUB-scoped?]
    const modulePages = [
      ["hồ sơ nội dung", url(hubA), "Content Profile", ["Football CP05", "Content Profile"], true],
      ["quản lý kênh", `${BASE_URL}/w/${ws}/hubs/${hubA}/channels`, "Channel Management", ["Football CP05", "Channel Management"], true],
      ["channel automation", `${BASE_URL}/w/${ws}/channel-automation`, "Channel Automation", null, false],
      ["cài đặt", `${BASE_URL}/w/${ws}/settings`, "Cài đặt", null, false],
      ["bài chờ duyệt", `${BASE_URL}/w/${ws}/approvals`, "Bài chờ duyệt", null, false],
      ["hub", `${BASE_URL}/w/${ws}/hubs/${hubA}`, "Football CP05", null, false],
      ["tổng quan", `${BASE_URL}/w/${ws}`, "Tổng quan", null, false],
      ["newsroom", `${BASE_URL}/w/${ws}/news`, "Newsroom", null, false],
      ["nội dung", `${BASE_URL}/w/${ws}/studio`, "Nội dung", null, false],
      ["ai agent", `${BASE_URL}/w/${ws}/agent`, "AI Agent", null, false],
    ];
    const spec = (n) => modulePages.find((p) => p[0] === n);
    for (const [label, size] of [["desktop", { width: 1280, height: 900 }], ["wide", { width: 1600, height: 900 }], ["tablet", { width: 820, height: 1000 }], ["mobile", { width: 390, height: 844 }]]) {
      await op.setViewportSize(size);
      const measured = [];
      for (const [name, target] of modulePages) {
        await op.goto(target);
        const m = await measureHeader(op);
        console.log(`  [diag] ${label}/${name}: ${JSON.stringify(m)}`);
        measured.push([name, m]);
      }
      check(measured.every(([, m]) => m !== null), `${label}: every module renders a visible shared ModuleHeader`);
      const ok = measured.filter(([, m]) => m);
      check(ok.every(([, m]) => m.h1Count === 1), `${label}: exactly one visible H1 per module`);
      check(new Set(ok.map(([, m]) => `${m.fontSize}/${m.fontWeight}`)).size === 1, `${label}: identical H1 size/weight (${ok.map(([n, m]) => `${n}=${m.fontSize}/${m.fontWeight}`).join(", ")})`);
      check(new Set(ok.map(([, m]) => `${m.iconW}x${m.iconH}`)).size === 1, `${label}: identical icon box (${ok.map(([, m]) => `${m.iconW}x${m.iconH}`)[0]})`);
      check(new Set(ok.map(([, m]) => m.left)).size === 1, `${label}: identical header left edge (${ok.map(([n, m]) => `${n}=${m.left}`).join(", ")})`);
      if (label === "wide") continue; // wide proves the shared max-width/left edge; the fixed 24/16 gutter is asserted for desktop/tablet/mobile
      const mobile = label === "mobile";
      check(new Set(ok.map(([, m]) => m.gutter)).size === 1, `${label}: identical header gutter (${ok.map(([, m]) => m.gutter)[0]}px)`);
      check(ok.every(([, m]) => m.fontSize === "24px" && m.fontWeight === "600" && /inter/i.test(m.titleFamily)), `${label}: H1 is Inter 24px/600`);
      check(ok.every(([, m]) => m.iconW === 48 && m.iconH === 48 && m.radius === "12px" && m.svgW === 24), `${label}: icon box 48px radius 12px, Lucide 24px`);
      check(ok.every(([, m]) => m.textGap === 12), `${label}: icon/text gap 12px`);
      check(ok.every(([, m]) => m.crumbSize === null || (m.crumbSize === "12px" && m.crumbWeight === "400")), `${label}: breadcrumb 12px/400 where present`);
      check(ok.every(([, m]) => m.gutter === (mobile ? 16 : 24)), `${label}: gutter ${mobile ? 16 : 24}px`);
      check(ok.every(([, m]) => m.crumbLabel === null || m.crumbLabel === "Đường dẫn"), `${label}: breadcrumb nav is accessible (aria-label "Đường dẫn")`);
      check(ok.every(([n, m]) => m.hubCrumbLinks === (spec(n)[4] ? 1 : 0)), `${label}: HUB-scoped modules show the real HUB once in the breadcrumb; global modules imply no HUB`);
      check(ok.every(([, m]) => m.hubLinesOutsideCrumb === 0), `${label}: no duplicate HUB context line outside the breadcrumb`);
      check(ok.every(([, m]) => m.overflow <= 0), `${label}: no horizontal overflow (${ok.map(([n, m]) => `${n}=${m.overflow}`).join(", ")})`);
      check(ok.every(([n, m]) => m.h1Text === spec(n)[2]), `${label}: canonical H1 labels (${ok.map(([, m]) => m.h1Text).join(" | ")})`);
      check(ok.every(([n, m]) => !spec(n)[3] || JSON.stringify(m.crumbs) === JSON.stringify(spec(n)[3])), `${label}: HUB-scoped breadcrumbs are exactly [HUB, module]`);
      check(ok.every(([n, m]) => !spec(n)[4] || m.crumbHrefs?.[0] === `/w/${ws}/hubs/${hubA}`), `${label}: HUB crumb links to the correct HUB`);
      await op.goto(url(hubA));
      await op.screenshot({ path: `test-results/module-header-${label}.png` }).catch(() => {});
    }
    // Approvals responsive regression (tablet/mobile): the tab nav must scroll locally, never widen the page; diagnose offending elements.
    for (const [label, size] of [["tablet", { width: 820, height: 1000 }], ["mobile", { width: 390, height: 844 }]]) {
      await op.setViewportSize(size);
      for (const scope of ["", "?status=expired", "?status=declined"]) {
        await op.goto(`${BASE_URL}/w/${ws}/approvals${scope}`);
        await shown(op.locator(tid("approvals-title")));
        const d = await op.evaluate(() => {
          const vw = window.innerWidth;
          const offenders = [...document.querySelectorAll("main *")].filter((e) => {
            if (e.closest('[class*="overflow-x-auto"]') && !e.matches('[class*="overflow-x-auto"]')) return false;
            const r = e.getBoundingClientRect();
            return r.width > 0 && r.right > vw + 1;
          }).slice(0, 5).map((e) => `${e.tagName.toLowerCase()}.${String(e.className).slice(0, 60)}`);
          const tabs = document.querySelector('nav[aria-label="Lọc yêu cầu"]');
          return { overflow: document.documentElement.scrollWidth - vw, offenders, tabsScrollable: tabs ? tabs.scrollWidth >= tabs.clientWidth : null, tabsFits: tabs ? tabs.getBoundingClientRect().right <= vw + 1 : null };
        });
        console.log(`  [diag] approvals ${label}${scope || "?pending"}: ${JSON.stringify(d)}`);
        check(d.overflow <= 0 && d.offenders.length === 0, `approvals ${label}${scope || "?pending"}: no horizontal overflow (${d.overflow}px; offenders=${d.offenders.join(",") || "none"})`);
        check(d.tabsFits === true, `approvals ${label}${scope || "?pending"}: filter tabs stay inside viewport (scroll locally)`);
        if (SHOTS) await op.screenshot({ path: `${SHOTS}/approvals-${label}${scope.replace(/\W+/g, "-") || "-pending"}.png`, fullPage: true });
      }
    }
    await op.setViewportSize({ width: 1280, height: 900 });
    await op.goto(url(hubA));
    // Sidebar structure. Auto Post is feature-gated server-side (SPORTS_NEWS_WORKSPACE_ID === workspace id); this fixture workspace is not
    // the Sports-News workspace, so it must be absent. The shape must be consistent with the gate in both directions; the "available"
    // shape is covered by the workspace-nav unit tests (automationAvailable true/false).
    const navGroups = await op.evaluate(() => [...document.querySelectorAll(".football-navigation > *")].map((g) => [...g.querySelectorAll("a")].map((a) => ({ label: a.textContent.replace(/\s+/g, " ").trim().replace(/ ·.*$/, ""), href: a.getAttribute("href") }))));
    const labelsOf = (g) => (g ?? []).map((l) => l.label);
    const autoPostShown = labelsOf(navGroups[1]).includes("Auto Post");
    console.log(`  [diag] sidebar groups: ${JSON.stringify(navGroups)} autoPost=${autoPostShown}`);
    check(labelsOf(navGroups[0]).join("|") === "Tổng quan", "sidebar: Tổng quan standalone");
    check(labelsOf(navGroups[1]).join("|") === (autoPostShown ? "Newsroom|Channel Automation|Auto Post|Bài chờ duyệt" : "Newsroom|Channel Automation|Bài chờ duyệt"), `sidebar: Social Automation order (Auto Post ${autoPostShown ? "available" : "unavailable"})`);
    check(autoPostShown === ((await op.locator(tid("nav-automation")).count()) > 0), "sidebar: Auto Post entry matches the server feature gate (no fake entry)");
    check(labelsOf(navGroups[2]).join("|") === "Nội dung|AI Agent", "sidebar: Content Studio = Nội dung, AI Agent");
    check(labelsOf(navGroups[3]).join("|") === "Channel Management|Channel Management|Content Profile|Content Profile", "sidebar: Control Center lists both authorized HUBs (channels then profiles)");
    check([hubA, hubB].every((h) => (navGroups[3] ?? []).some((l) => l.href === `/w/${ws}/hubs/${h}/channels`) && (navGroups[3] ?? []).some((l) => l.href === `/w/${ws}/hubs/${h}/profiles`)), "sidebar: Control Center links keep each HUB's channels/profiles context");
    check(labelsOf(navGroups[4]).join("|") === "Football CP05|Other CP05" && (navGroups[4] ?? []).every((l) => /\/hubs\/[0-9a-f-]{36}$/.test(l.href)), "sidebar: HUB group lists both HUBs with their detail routes");
    check(navGroups.length === 5, "sidebar: no unexpected extra groups");
    check(!/Publishing Queue|Analytics|Sắp có/.test(await op.locator(".football-sidebar").innerText()), "sidebar hides inactive Publishing Queue/Analytics placeholders");
    await op.keyboard.press("Tab");
    check(await op.evaluate(() => document.activeElement !== document.body), "keyboard focus reaches the page via Tab");

    // 9. Desktop/mobile x Light/Dark/System --------------------------------------------------------------------------------------
    const settings = `${BASE_URL}/w/${ws}/settings`;
    for (const [label, size] of [["desktop", { width: 1280, height: 900 }], ["mobile", { width: 390, height: 844 }]]) {
      await op.setViewportSize(size);
      for (const theme of ["light", "dark", "system"]) {
        await op.emulateMedia({ colorScheme: "dark" });
        await op.goto(settings);
        await shown(op.locator(tid("theme-control")));
        await op.selectOption(tid("theme-control"), theme);
        await op.goto(url(hubA, `?channel=${chan}&sensitive=1`));
        check(await shown(op.locator(tid("hub-profiles-page"))) && await shown(op.locator(tid("preview-table"))), `${label}/${theme}: Content Profiles + preview render`);
        check((await hasDark(op)) === (theme !== "light"), `${label}/${theme}: theme applied (system follows the emulated dark scheme)`);
        check(await noHorizontalOverflow(op), `${label}/${theme}: no horizontal overflow`);
        if (SHOTS) await op.screenshot({ path: `${SHOTS}/content-profiles-${label}-${theme}.png`, fullPage: true });
      }
    }
    await op.emulateMedia({ colorScheme: null });
    await op.goto(settings);
    await op.selectOption(tid("theme-control"), "system");

    classifyBrowserErrors();
    check(browserErrors.length === 0, `no browser errors${browserErrors.length ? `: ${browserErrors.join(" | ")}` : ""}`);
  } catch (error) {
    failures += 1;
    console.log(`  FAIL - unexpected error: ${error.message}`);
  } finally {
    await browser.close();
  }
  console.log(failures === 0 ? "All CP05 content-profiles E2E checks passed." : `${failures} CP05 content-profiles E2E check(s) failed.`);
  process.exit(failures === 0 ? 0 : 1);
})();
