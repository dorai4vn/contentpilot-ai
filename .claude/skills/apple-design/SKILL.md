---
name: apple-design
description: Use for explicit Apple-inspired UI design review and accessibility audit in the AI Design Stack.
disable-model-invocation: true
---

# Apple Design — project review adapter

Read project-root `DESIGN.md`, `CLAUDE.md` and the approved product design system. This is a local curated adapter, not the upstream plugin. Apply Apple's principles to the target platform; do not imitate a proprietary interface or claim Apple certification.

- Review purpose, hierarchy, typography, spacing, material, color, states, navigation, feedback, agency, accessibility and platform conventions. Preserve original branding and canonical controls.
- Evaluate normal text contrast at least 4.5:1, large text and meaningful non-text controls at least 3:1; check keyboard/focus, labels, screen readers, touch targets, text scaling, reduced motion and solid fallbacks.
- Check Light/Dark/System where supported, actual rendered backgrounds, empty/error states, destructive confirmations, no fake/live metrics. A visual-only change must not alter data or access.
- Return findings in severity order with screenshot or file:line evidence, reason, concrete fix and verification steps. Cite the actual consulted reference, distinguish judgment from verified HIG. If no rendered screen/browser, report unverified visual checks. Do not silently change code in review mode.
- Glass belongs primarily on navigation/controls; keep data and content legible, avoid stacking translucent layers. No full-screen effects by default.

Pinned source: [Apple Design Skill](https://github.com/dickwu/apple-design-skill/tree/eb3fb3a0dccdd957c53a48a28c258cd9163d942b); [web build](https://github.com/dickwu/apple-design-skill/blob/eb3fb3a0dccdd957c53a48a28c258cd9163d942b/references/web-build.md); [Liquid Glass guidance](https://github.com/dickwu/apple-design-skill/blob/eb3fb3a0dccdd957c53a48a28c258cd9163d942b/references/hig/liquid-glass.md); [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/).
