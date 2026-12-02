/**
 * CP01 smart-entry helpers for the E2E scripts.
 *
 * /dashboard now resolves the landing page: a user with exactly one authorised workspace is redirected straight to
 * /w/{id}; zero workspaces show the creation form; several show the picker (or the remembered default). Creating the
 * first workspace therefore ends on /w/{id} (the list no longer flashes), and a returning one-workspace user lands on
 * the workspace Overview instead of /dashboard.
 */
const UUID = "[0-9a-f-]{36}";
/** Landing after login/sign-up: creation form (0 workspaces) or the workspace overview (1 / remembered default). */
const LANDING = new RegExp(`/(dashboard|w/${UUID})(\\?|$)`);
const WORKSPACE_HOME = new RegExp(`/w/${UUID}$`);

/** Fills the creation form on /dashboard (0 workspaces), submits it and returns the new workspace id from the URL. */
async function createFirstWorkspace(page, name) {
  await page.fill('input[name="name"]', name);
  await page.click('button:has-text("Tạo không gian làm việc")');
  await page.waitForURL(WORKSPACE_HOME, { timeout: 20000 });
  return new URL(page.url()).pathname.split("/").pop();
}

module.exports = { LANDING, WORKSPACE_HOME, createFirstWorkspace };
