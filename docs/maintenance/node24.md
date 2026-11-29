# Node 24 LTS maintenance (issue #52)

- Runtime: `.nvmrc` = 24, `engines.node` = `>=24`, `@types/node` ^24. `npm ci`, lint, typecheck, test, build verified on Node 24.22.3 locally.
- Vercel: Node 24.x is a supported runtime; project setting is changed separately by the owner (no deployment writes here).
- Workflows: the GitHub App cannot modify `.github/workflows`, so the change is delivered as `node24-workflows.patch`. Apply with `git apply docs/maintenance/node24-workflows.patch`.

| Action | Old | New (SHA-pinned) | `using` |
|---|---|---|---|
| actions/checkout | v4 | v7.0.1 `3d3c42e5aac5ba805825da76410c181273ba90b1` | node24 |
| actions/setup-node | v4 | v7.1.0 `949feb2413d6458794dcd2491c4babbbce0c15c1` | node24 |
| anthropics/claude-code-action | `4411a9e…` (v1) | unchanged | composite; inner oven-sh/setup-bun v2.2.0 is node24 |
| actions/upload-artifact | not used | n/a | n/a |

`FORCE_JAVASCRIPT_ACTIONS_TO_NODE24` is not used. `sports-news.yml` has no `uses:` steps.
