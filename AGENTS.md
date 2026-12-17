<!-- BEGIN:nextjs-agent-rules -->

## This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` (resolved from this file's directory; in monorepos the `next` package may not be visible from the repo root) before writing any code. Heed deprecation notices.

This block is written and re-added by `next dev` — verify at `node_modules/next/dist/server/lib/generate-agent-files.js`. Removing it from a diff only re-creates the uncommitted change; committing it with your work keeps the tree clean.

<!-- END:nextjs-agent-rules -->

## Use installed tools and skills when relevant (Owner rule)

- Before starting work, identify available, already-installed plugins, connectors, skills and project tools relevant to the task. Use the applicable specialized tools and follow their instructions instead of defaulting to manual or generic workarounds. Do not require the Owner to remind you.
- For feature work, use the existing pinned GitHub Spec Kit integration and its relevant skills (specify, clarify, plan, tasks, analyze, implement, checklist) to keep acceptance criteria, implementation, tests and QC evidence traceable. Reuse an approved spec and existing branch/PR; do not unnecessarily restart the workflow or install duplicate tools.
- Use the GitHub connector for supported repository and PR operations. Use other installed integrations only when they are relevant and authorized for the task. If a tool is unavailable or unsuitable, explain the limitation and use a safe supported alternative.
- Tool use never grants additional permissions: preserve project security rules, scope, approval boundaries, exact CI gates, and the distinction between merging, deployment and activation. No secrets, production changes or real sends without explicit authorization. Do not introduce unrelated dependencies, workflow changes or duplicate jobs merely to use a tool.
