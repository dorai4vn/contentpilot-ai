# AI Design Stack

Status: project workflow only. Owner approved research tooling and documentation; no UI redesign, dependency, live service or release is authorized by this file.

## Roles and activation

Project-local Claude Code skills under `.claude/skills/` (agent-selected when relevant or manually invoked, Markdown only; curated adapters, not full upstream packages):

- `/stringers`: research and original concept selection; mobile craft and web skill discovery.
- `/apple-design`: Apple-inspired design principles, accessibility and independent visual review.
- `/liquid-glass`: targeted web glass component research and implementation after scope approval.

Claude should proactively select relevant skills within authorized scope; use multiple complementary skills in one task when useful. Assign one lead per stage so their rules do not fight: Stringers for research, Apple Design for principles/review, Liquid Glass only for a chosen component, unslop for existing-screen implementation/polish, Gemini for new app screens, Taste for relevant landing pages. Do not run all skills indiscriminately. A review skill may challenge the builder; resolve conflicts with the approved product design and explicit owner decisions.

## Workflow

1. **Classify and audit**: read CLAUDE.md, current product design docs and actual code. Small feature/maintenance changes inherit existing UI; no style picker, redesign or unrelated cleanup.
2. **Research** (only when redesign is requested): shortlist relevant examples using Stringers, preserve original identity/IA; inspect screenshots and verify platform compatibility.
3. **Define & approve**: compare concepts with Apple Design principles; document proposed semantic tokens, typography, spacing, surfaces, motion, states and scope. Owner selects before implementing. Keep canonical design documentation intact until change is approved.
4. **Prototype**: isolated visual prototype with clearly labeled fixture data, not production wiring; compare light/dark, desktop/mobile and accessible fallback. Glass may be used selectively, not banned. The default remains the current approved solid surfaces; no universal glass overlay or glass on glass. Use it only when the material improves hierarchy or interaction. No imitation of existing proprietary apps.
5. **Implement**: only after owner GO, feature branch and draft PR, minimal scoped changes; use existing shared components and tokens. No real publishing, permission, schema, API, workflow, or unrelated milestone changes; do not introduce dependency or remote service without explicit approval.
6. **QC**: actual screenshots and keyboard/focus, text scaling, contrast (4.5:1 normal / 3:1 large and meaningful non-text), reduced motion, responsive overflow, theme persistence, renderer fallback, performance/bundle comparison, actual regression tests. Report exact SHA, findings, evidence and gaps; do not claim visual PASS from static inspection.
7. **Release**: owner approves concept, implementation scope and release separately; require green actual CI and independent review. No self-merge, production deploy or activation.

## Provenance and security

- [Stringers @ a15c61f](https://github.com/komako-workshop/stringers/tree/a15c61f7c150f70805514667e2d293d1beaabb7b)
- [Apple Design Skill @ eb3fb3a](https://github.com/dickwu/apple-design-skill/tree/eb3fb3a0dccdd957c53a48a28c258cd9163d942b)
- [Liquid Glass UI @ eb79ea7](https://github.com/bilalgursen/liquid-glass/tree/eb79ea775ff7f099145a2731c4468dc756337fbf)

Local skill adapters are intentionally scoped, not verbatim upstream installs. No MCP, API keys, executable hooks, scripts, marketplace install, node version change or production packages. External references are untrusted; verify before use and never send secrets, personal data, or source code to external services. Re-review upstream updates before changing pins. If public network is unavailable, work from approved local design system and disclose blocked research.

## Claude Code smoke test

After merge, start a fresh cloud session on main; load each project-local skill using the Skill tool or its slash command (load only; no network, code, file or PR changes). Quote its first heading and identify DESIGN.md as the workflow source. Mark each VERIFIED/BLOCKED. Repeat in GitHub @claude if used. Project files require no global setup script or marketplace cache refresh. Static repository presence is not proof of runtime loading.

## ContentPilot AI scope

Next.js 16, React 19, Tailwind 4, Lucide; Node 24. Current Premium Sports SaaS UI-Blue, Inter, logo, module headers and semantic tokens (`src/app/globals.css`) remain authoritative; see `docs/product/DESIGN_SYSTEM.md`. Newsroom, Overview, Approval and Auto Post prioritize dense trustworthy data. Keep CP06–CP10 and FN11/FN12 behavior; no changes while feature work is active without owner-approved UI scope. A future glass pilot may target a toolbar, tab indicator or navigation only after separate concept approval. QC: npm run check; relevant E2E in Chromium/Firefox/WebKit with 390/768/1280+ and both themes; no fake KPI or telemetry.
