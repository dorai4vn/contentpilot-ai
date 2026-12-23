import { readdirSync } from "node:fs";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import Loading from "./loading";

const dir = dirname(fileURLToPath(import.meta.url));

// UX-04: Channel Automation owns exactly this route surface; no nested route (channel CRUD / credential / group) exists under it.
it("UX-04: the Channel Automation route tree is the bounded known set (one page, no sub-route, no route handler)", () => {
  const entries = readdirSync(dir, { withFileTypes: true });
  expect(entries.filter((e) => e.isDirectory())).toEqual([]);
  expect(entries.map((e) => e.name).filter((n) => /^(page|layout|loading|route)\.tsx?$/.test(n)).sort()).toEqual(["loading.tsx", "page.tsx"]);
});

it("UX-04: the only server actions are config save, stop and bulk apply (no channel create/delete, credential or group mutation)", async () => {
  const src = await import("node:fs").then((fs) => fs.readFileSync(`${dir}/actions.ts`, "utf8"));
  const names = [...src.matchAll(/export async function (\w+)/g)].map((m) => m[1]).sort();
  expect(names).toEqual(["bulkApplyAction", "saveChannelAutomationAction", "setStopAction"]);
});

it("UX-10: the loading state renders an accessible busy skeleton", () => {
  const html = renderToStaticMarkup(Loading());
  expect(html).toContain('data-testid="channel-automation-loading"');
  expect(html).toContain('aria-busy="true"');
});
