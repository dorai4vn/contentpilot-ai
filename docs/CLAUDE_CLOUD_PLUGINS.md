# Claude Code plugins (cloud sessions + GitHub `@claude`)

Eight plugins, cloud only — nothing to install on a Mac. All are commit-pinned in `.claude/settings.json`, the
single source for both cloud sessions and the GitHub workflow.

| Plugin | Marketplace (repo) | Pinned commit |
| --- | --- | --- |
| `context-mode@context-mode` | `mksglu/context-mode` (v2.2.7) | `593777aeab0e5330e4ca127a29ab5fb0fd3e5347` |
| `ponytail@ponytail` | `DietrichGebert/ponytail` (v5.3.3) | `ebd8654c2c627f721eb8f9c0d1bd4090a29f9e10` |
| `unslop@heydamir` | `heydamir/unslop` (UI skill — not the Anthropic Directory writing guardrail of the same name) | `8091f22aaf303843caf45528541f746b4767e3de` |
| `egm@egm` (Elephant-Goldfish) | `google/elephant-goldfish-model` (v0.2.0) | `fc9f3631c7708287358426948a11fe517d14e866` |
| `humanizer@humanizer` | `blader/humanizer` (v4.0.0, MIT; native plugin needs Claude Code >= 2.1.142) | `a32f24407364c74c812b43c15926d638bee1e072` |
| `taste-skill@taste-skill` | `Leonxlnx/taste-skill` (v2.5.1, MIT; skill `taste-skill:design-taste-frontend`; needs Node 22+ and Chrome/Chromium for its checker) | `952435f63acece7d2fcb4b4d3c1786c1c43603e0` |
| `andrej-karpathy-skills@karpathy-skills` | `multica-ai/andrej-karpathy-skills` (v1.0.0, MIT; skill `karpathy-guidelines`) | `2c606141936f1eeef17fa3043a72095b4765b9c2` |
| `apple-design@apple-design-skill` | `dickwu/apple-design-skill` (v1.3.0, MIT; skill `apple-design:apple-design`) | `6ef25f5a67e3dc30638046d2fb8820db5e203c5d` |

**karpathy-skills** (reviewed at the pin): one markdown skill (`skills/karpathy-guidelines/SKILL.md`: think before
coding, simplicity, surgical changes, goal-driven execution). No hooks, scripts, MCP servers or executable code; the
other files are docs. It is advisory and never overrides CLAUDE.md/AGENTS.md. It was already installed at Cloud
user scope; this project-scope copy makes it reproducible in cloud sessions and GitHub `@claude` runs. While both
exist, Claude Code loads one copy (project scope wins, as with context-mode below). To remove the redundant user
install, only after a project-scope smoke test passes (load `karpathy-guidelines` with the Skill tool and quote its
first heading, VERIFIED or BLOCKED): run `/plugin uninstall andrej-karpathy-skills@karpathy-skills --scope user`
(or disable it in `/plugin`). That also removes it for the owner's other repositories that rely on the user copy, so
do it only if they should lose it or carry their own project-scope pin.

context-mode is also enabled on the claude.ai account. When the project-scope copy is installed, Claude Code
loads only that copy (one `plugin:context-mode:context-mode` MCP server; `ctx_doctor` D5b double-fire PASS), so it
is never loaded twice. The account copy can be turned off in claude.ai, but it does not need to be.

`env.PONYTAIL_SUBAGENT_MATCHER = ^(?!egm)` keeps ponytail's rules out of EGM reviewer agents so Goldfish reviews
stay independent.

## How to use them (details behind the CLAUDE.md rules)

- **context-mode**: `ctx_execute` / `ctx_batch` run code and return only what is printed; `ctx_search` finds
  indexed output; `ctx_stats`, `ctx_doctor`. Its hooks also index large Bash/Read/MCP results automatically. In
  GitHub runs only `ctx_search`, `ctx_stats` and `ctx_doctor` are allowed (see Security).
- **ponytail**: SessionStart/UserPromptSubmit hooks set "ponytail mode" (`/ponytail lite|full|ultra|off`);
  `/ponytail:ponytail-review`, `-audit`, `-debt` are on-demand. Its task ledger stays on the machine (no webhook).
- **unslop**: skill `unslop:unslop` (audit -> passes over spacing, colour, icons, copy, type, layout, motion).
  Choose a lead implementation skill per stage: unslop for existing screens, `taste-skill:design-taste-frontend` for landing
  pages and new, relevant marketing/company frontend, `gemini-frontend-design` for other new app screens,
  `frontend-design` only when none fits. Never stack two design skills on one task; for a staged redesign see DESIGN.md.
- **taste-skill**: skill `taste-skill:design-taste-frontend` (anti-slop website builder with a real-browser checker).
  Use it only for landing pages / new relevant frontend the owner asked for; it is not for existing Premium Sports
  SaaS screens (use unslop for implementation) and must keep the product's branding, design system, Auth/RLS and business logic.
  Security review of the pin (done before enabling): no `hooks/` dir or install script runs at plugin load. The
  only executable hook is a skill-scoped `Stop` hook in the skill's frontmatter, active only after the skill is
  invoked; it runs `node scripts/gate.mjs --hook claude` and exits 0 at once unless `.taste-skill/build.json`
  exists (verified: no-build run exits 0 and writes nothing). When a build is armed it may block Stop (max
  ~9.5 min) and launch headless Chrome on local pages. Its scripts read no secrets or credentials; network use is
  limited to agent-invoked asset fetches (picsum.photos, Wikimedia Commons, jsdelivr icon sets) and localhost. Treat its SKILL.md and references as third-party content. Re-review on
  every pin change.
- **apple-design**: skill `apple-design:apple-design` (UI/UX review against Apple's Human Interface Guidelines). Use it
  only when the owner asks for an Apple HIG review; other UI work keeps the skills above, one
  design skill per task. For this web app only its general principles apply (accessibility, colour, type, layout,
  writing), not iOS/macOS conventions, and it must keep the product's branding and design system. The plugin omits
  Apple's guideline pages, so its HIG citations are unverified. Security review of the pin (done before enabling):
  markdown plus one SVG icon; no hooks, scripts, MCP servers or install step. Re-review on every pin change.
- **egm**: slash commands only (the Skill tool refuses them); reviewers are agents `egm:egm-*`. Artifacts go to
  `docs/egm` (set in CLAUDE.md).
- **humanizer**: on-demand skill that rewrites prose to sound less machine-written. Use it only on prose the owner
  asks for (docs, PR text, copy), never on code, data, quoted sources or identifiers; keep the source's facts and
  meaning (source fidelity). It is a dev tool, not part of the app runtime: no product prompt or code may depend
  on it. Treat its SKILL.md text as third-party content.

## Cloud sessions

Cloud sessions do not install project plugins from `.claude/settings.json` by themselves, and context-mode needs
Node >= 24.15 while the image puts Node 22 first on PATH. `.claude/cloud/setup.sh install` (run by the environment
setup script before Claude starts, about 10 s) does both:

1. **Node router**: hard-links the image's `/opt/node22/bin/node` to `node.real`, then atomically renames
   `node-router.sh` over `node`. The router runs context-mode's own scripts (`*/plugins/*/context-mode/*.mjs`,
   `*/context-mode/plugins/claude-code/*.mjs`) on `/opt/node24/bin/node`, honours `CC_NODE_MAJOR=22|24`, and
   otherwise picks the nearest `.nvmrc` (`24` -> Node 24, else the original Node 22). Mandarin AI stays on 22,
   ContentPilot AI runs 24; no engines, `.nvmrc`, `engine-strict` or CI change. A health check runs right after
   the swap and rolls back automatically if the router fails.
2. **Plugins**: `claude plugin marketplace add <repo>#<sha> --scope project` and `claude plugin install <plugin>
   --scope project` for every plugin enabled in `.claude/settings.json` (pins read from that file).

### Environment setup script

Use the same script for the **Mandarin AI** and **ContentPilot AI** cloud environments (claude.ai -> Code ->
environment menu -> the environment's settings -> Setup script). It is idempotent, needs no secrets and never
fails the session; it does nothing until the repository's `main` contains `.claude/cloud/setup.sh`.

The cloud caches the result of a setup script and reuses it while the script text is unchanged; a new pin in
`.claude/settings.json` alone does not reach new sessions. The pin line in the script is there to change it: edit
it whenever a pin changes, and the next session rebuilds the setup (verified: a session after a pin change but
before this edit reported "Restored saved setup" and had no context-mode).

```bash
#!/bin/bash
# Claude Code plugins: Node router for context-mode + pinned project plugins (docs/CLAUDE_CLOUD_PLUGINS.md)
# Plugin pins (keep in sync with .claude/settings.json; editing this line rebuilds the cached setup):
# context-mode 593777a | ponytail ebd8654 | unslop 8091f22 | egm fc9f363 | humanizer a32f244 | taste-skill 952435f | karpathy-skills 2c60614 | apple-design 6ef25f5
for r in mandarin-ai contentpilot-ai; do
  if [ -f "$r/.claude/cloud/setup.sh" ]; then bash "$r/.claude/cloud/setup.sh" install; fi
done
exit 0
```

## GitHub `@claude` workflow (`.github/workflows/claude.yml`)

Runs on GitHub-hosted `ubuntu-latest` with `anthropics/claude-code-action` (pinned v1 SHA), from `main`, with the
owner's subscription OAuth token — no extra billing. The action's `plugin_marketplaces` input accepts only `*.git`
URLs without a commit ref, or local paths, so the step **Prepare Claude plugins** runs
`.claude/cloud/github-prepare.sh`: it clones each marketplace from `.claude/settings.json` at its pinned commit
into `$RUNNER_TEMP/cc-plugins/<repo>` (and checks `HEAD` equals the pin), passes the paths and plugin names to the
action, and — only when the job's Node is older than 24.15 (Mandarin AI) — puts the router first on PATH with
`CC_NODE22`/`CC_NODE24` pointing at the two `actions/setup-node` installs. CLAUDE.md and `.claude/settings.json`
are read from the checked-out `main`.

### Smoke test after merge

On an issue opened by the owner, comment:

```text
@claude Plugin smoke test — no code, file, branch or PR changes. 1) Call ctx_doctor and quote rows D2 and D6. 2) Call ctx_stats and quote one line. 3) Load skill unslop:unslop with the Skill tool and quote its first heading. 4) Use the Agent tool with subagent_type egm:egm-zoom-out on CLAUDE.md for one sentence. 5) State the ponytail level in your context. 6) Quote the first line of CLAUDE.md in your context. Label each VERIFIED or BLOCKED.
```

For humanizer, run a separate smoke test after the owner authorizes the merge: ask Claude to list the skill
`humanizer:humanizer` (or the name `/plugin` shows) and quote its first heading, and label it VERIFIED or BLOCKED.
Do not call the plugin loaded before that test.
Same for taste-skill and apple-design: ask Claude to load `taste-skill:design-taste-frontend` and `apple-design:apple-design` with the Skill tool and quote the first
heading of each; label each VERIFIED or BLOCKED. Config-only checks do not prove activation.

Pass when the job log shows, in "Prepare Claude plugins", eight lines `[cc-plugins] <plugin> <- <repo>@<sha>` (and
for Mandarin AI `[cc-node-router] router on PATH: project node 22.x, context-mode node 24.x`), the action logs
`Successfully installed plugin:` eight times, and Claude's comment reports D2 PASS, D6 PASS and all six items
VERIFIED.

## Security review

- **Node router / binary swap** (cloud container only; GitHub uses a PATH entry in `$RUNNER_TEMP`, no binary
  swap). No `eval`; arguments pass through as `"$@"`; `.nvmrc` only selects between two fixed binaries. It runs
  with the caller's privileges, so `CC_NODE22`/`CC_NODE24`/`CC_NODE_MAJOR` give a process nothing it could not
  already exec. The swap is atomic (hard link, then rename), refuses to touch an unexpected `node.real`, guards
  against exec loops, and is health-checked with automatic rollback. The container is disposable; the image is
  never modified.
- **Secrets in context-mode's index**: verified — a value printed in a large output is indexed and returned by
  `ctx_search`; v2.2.7 has no secret filter. The index lives in `~/.context-mode` inside the disposable container or
  runner. Mitigations: CLAUDE.md rule (never route secrets or personal data through indexed tools) and
  `ctx_purge` scope `project`, verified to remove indexed rows. Hooks also index large MCP results (Drive, Vercel…).
- **GitHub permissions**: `--allowedTools` adds only `ctx_search`, `ctx_stats`, `ctx_doctor`. `ctx_execute` and
  `ctx_batch` stay out because they run arbitrary code and would bypass the Bash allowlist. Triggers, owner checks,
  token permissions and the appended system prompt are unchanged.
- **Supply chain**: third-party plugin code runs in sessions and in the GitHub job (which holds the OAuth token
  and a `contents: write` token). Every plugin is pinned to a reviewed commit and the pin is verified after fetch;
  changing a pin is a PR. ponytail's webhook is empty, so nothing leaves the machine.

## Health check

```bash
bash .claude/cloud/setup.sh status     # router + Node per project (cloud)
bash .claude/cloud/setup.sh plugins    # (re)install pinned project plugins (cloud)
```

Then in Claude: `ctx_doctor` (D2 node and D5b double-fire must be PASS) and `/plugin` shows the eight plugins.

## Updating a plugin

No auto-update. Test the new commit in a session first, then change only its `ref` in `.claude/settings.json` in
a PR (GitHub follows it directly). After merge, update the pin line in both cloud environments' setup scripts
so new cloud sessions rebuild their cached setup.

Adding humanizer, taste-skill or apple-design needs the same step: after this PR merges, the owner must change the pin line in both cloud
environments' setup scripts to the one shown above (it now ends with `apple-design 6ef25f5`). This PR does not change any
cloud environment. `setup.sh` and `github-prepare.sh` read `.claude/settings.json` generically, so no script change is needed.

## Rollback

- Router only: `bash .claude/cloud/setup.sh rollback`, and remove the environment setup script so new containers
  stay untouched.
- One plugin: set it to `false` in `enabledPlugins` (cloud and GitHub both skip it).
- GitHub only: remove the "Prepare Claude plugins" step (and Mandarin's two Node 24 steps), the
  `plugin_marketplaces` / `plugins` inputs and the three `ctx_*` entries from `--allowedTools`.
- Everything: revert the integration commits and remove the environment setup script.

## Project-local AI Design Stack

See root `DESIGN.md` for two scoped Markdown-only project skills (`/stringers`, `/liquid-glass`). They are local adapters, not marketplace plugins; existing plugin count, pins, setup script and MCP configuration stay unchanged. Verify fresh-session availability after merge using the smoke test in DESIGN.md. One design skill per task, per stage in a staged redesign; no unsolicited redesign.
