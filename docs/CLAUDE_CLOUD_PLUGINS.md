# Claude Code cloud plugins

Four plugins, cloud only (nothing to install on a Mac):

| Plugin | Source | Pin | Where it is declared |
|---|---|---|---|
| context-mode | claude.ai account plugin sync (`context-mode` marketplace) | version synced by claude.ai (2.2.7 when integrated) | claude.ai account — not in this repo, so it is never installed twice |
| ponytail | `DietrichGebert/ponytail` | commit `ebd8654c2c627f721eb8f9c0d1bd4090a29f9e10` (v5.3.3) | `.claude/settings.json` |
| unslop (UI skill) | `heydamir/unslop` — marketplace `heydamir` (not the Anthropic Directory writing guardrail of the same name) | commit `8091f22aaf303843caf45528541f746b4767e3de` | `.claude/settings.json` |
| Elephant-Goldfish (`egm`) | `google/elephant-goldfish-model` | commit `fc9f3631c7708287358426948a11fe517d14e866` (v0.2.0) | `.claude/settings.json` |

`env.PONYTAIL_SUBAGENT_MATCHER = ^(?!egm)` keeps ponytail's rules out of EGM reviewer agents, so Goldfish reviews
stay independent.

## Node runtime isolation

context-mode starts its MCP server and hooks with `node` from PATH and needs Node >= 24.15; the cloud image puts
Node 22 first on PATH. `.claude/cloud/setup.sh` replaces `/opt/node22/bin/node` (inside the disposable cloud
container only) with `.claude/cloud/node-router.sh`, which runs:

1. context-mode plugin scripts (`*/.claude/plugins/*/context-mode/*.mjs`) on `/opt/node24/bin/node`;
2. anything with `CC_NODE_MAJOR=22|24` on that version;
3. everything else by the nearest `.nvmrc` from the working directory: `24` -> Node 24, otherwise the original
   Node 22 (`/opt/node22/bin/node.real`).

So Mandarin AI keeps Node 22 (engines, `.nvmrc`, `engine-strict`, CI untouched) and ContentPilot AI runs on the
Node 24 its `.nvmrc`/engines ask for. GitHub Actions never runs this script.

## Cloud environment setup script

Paste into claude.ai -> Code -> environment settings (the "Mandarin AI" and "ContentPilot AI" environments) ->
Setup script. It runs before Claude starts (about 10 s), is idempotent and never fails the session. Cloud sessions do
not install project plugins from `.claude/settings.json` on their own, so the script also adds the pinned
marketplaces and installs every plugin enabled there (`setup.sh plugins`), reading the pins from that file:

```bash
#!/bin/bash
# Claude Code plugins: Node router for context-mode (see docs/CLAUDE_CLOUD_PLUGINS.md)
for r in mandarin-ai contentpilot-ai; do
  if [ -f "$r/.claude/cloud/setup.sh" ]; then bash "$r/.claude/cloud/setup.sh" install; fi
done
exit 0
```

## GitHub `@claude` workflow (`.github/workflows/claude.yml`)

Runs on GitHub-hosted `ubuntu-latest` with `anthropics/claude-code-action` (pinned v1 SHA), from `main`, with the
owner's subscription OAuth token — no extra billing. The action's `plugin_marketplaces` input only takes `*.git`
URLs (no commit ref) or local paths, so the step **Prepare Claude plugins** runs `.claude/cloud/github-prepare.sh`:

- clones each marketplace at its pinned commit into `$RUNNER_TEMP/cc-plugins/<repo>` (ponytail, unslop, egm pins
  are read from `.claude/settings.json`; context-mode is pinned in the script to v2.2.7
  `593777aeab0e5330e4ca127a29ab5fb0fd3e5347`, the version the cloud sync runs) and passes those paths and the plugin
  names to the action, which runs `claude plugin marketplace add` / `claude plugin install`;
- if the job's Node is older than 24.15 (Mandarin AI: `.nvmrc` 22), puts `node-router.sh` first on PATH with
  `CC_NODE22`/`CC_NODE24` pointing at the two `actions/setup-node` installs, so only context-mode runs on Node 24.
  ContentPilot AI already runs Node 24, so no router is installed there.

`--allowedTools` gains only `ctx_search`, `ctx_stats` and `ctx_doctor`. `ctx_execute` / `ctx_batch` are left out on
purpose: they run arbitrary code and would bypass the Bash allowlist. `Skill` and `Agent` (unslop, egm) need no
extra permission. CLAUDE.md and `.claude/settings.json` (including `PONYTAIL_SUBAGENT_MATCHER`) are read from the
checked-out `main`, so all of this takes effect only after the PR is merged.

Evidence in the job log: step "Prepare Claude plugins" prints each `plugin <- repo@sha` and the router line; the
action prints `Successfully installed plugin: …` for each of the four.

## Health check

```bash
bash .claude/cloud/setup.sh status
```
Re-install project plugins only: `bash .claude/cloud/setup.sh plugins`.
Then in Claude: run `ctx_doctor` (D2 node must be PASS), and check `/plugin` lists ponytail, unslop, egm as enabled.

## Updating a plugin

Do not auto-update. Test the new commit in a session first, then change only the `ref` in `.claude/settings.json`
in a PR. context-mode updates come from claude.ai; run `ctx_doctor` after each one.

## Rollback

- Runtime only: `bash .claude/cloud/setup.sh rollback` (restores the original Node 22 binary in this container);
  remove the setup script from the environment so new containers stay untouched.
- One plugin: set it to `false` in `enabledPlugins` (or remove its marketplace entry) in `.claude/settings.json`.
- GitHub only: remove the "Prepare Claude plugins" step (and Mandarin's two Node 24 steps), the
  `plugin_marketplaces`/`plugins` inputs and the three `ctx_*` entries from `--allowedTools` in `claude.yml`.
- Everything: revert the integration commits (`git revert <commit>…`) and remove the environment setup script.
