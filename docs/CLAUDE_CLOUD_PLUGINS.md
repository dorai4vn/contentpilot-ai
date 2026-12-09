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
- Everything: revert the integration commit (`git revert <commit>`) and remove the environment setup script.
