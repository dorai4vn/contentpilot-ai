---
name: liquid-glass
description: Use for an explicitly approved Liquid Glass control prototype or implementation on a compatible React web app.
disable-model-invocation: true
---

# Liquid Glass — project implementation adapter

Read `DESIGN.md`, the approved component specs and `CLAUDE.md`. This is a local curated adapter; no component library is installed by this skill. It does not authorize a redesign or production rollout.

- Confirm the actual stack: React 19, Tailwind v4 and import alias; this kit targets web, not React Native or SwiftUI. Check the precise target component source, dependencies, license, browser/runtime support and upstream documentation at the pinned revision before adding any files.
- Use a single meaningful control as a pilot (tabs, toolbar, selector, slider); preserve semantic roles, keyboard and pointer interaction, focus, and current data callbacks. Use project semantic tokens. No new slider unless the product actually has an adjustable continuous value.
- Keep content cards, tables, data grids and reading/learning surfaces solid by default. Avoid glass-on-glass, excess refraction, glare, infinite animations and unnecessary GPU work. Provide accessible solid fallback for unavailable WebGL2 and reduced motion/transparency preferences; keep controls operable if renderer fails.
- Do not replace confirmation, emergency stop, auth, publishing or learning safety behavior; always preserve existing handlers. No UI SDK beta or new runtime dependencies without separate approval and lockfile review.
- Do not auto-run a remote installer, fetch mutable registry commands, or execute shaders/scripts without review. After separate implementation approval, use verified source files from the pinned commit and document files/dependencies; test browser fallback, cleanup, bundle size and interaction performance.
- For Expo/native, use platform-supported materials via the approved native design system instead. Review actual devices; no fake 60fps claims.

Pinned source: [Liquid Glass UI](https://github.com/bilalgursen/liquid-glass/tree/eb79ea775ff7f099145a2731c4468dc756337fbf); [upstream skill](https://github.com/bilalgursen/liquid-glass/blob/eb79ea775ff7f099145a2731c4468dc756337fbf/skills/liquid-glass/SKILL.md); [slider docs](https://liquidglass.onemorethink.dev/docs/slider).
