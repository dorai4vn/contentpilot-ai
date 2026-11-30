import { existsSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

import nextConfig from "../../../next.config";

const SRC = resolve(__dirname, "../..");
const FORBIDDEN = [
  "@huggingface/transformers", "onnxruntime-node", "onnxruntime-common",
  "sports-news/image-acquisition", "sports-news/source-photo",
  "sports-news/editor", "sports-news/feeds",
];

function resolveImport(from: string, spec: string): string | null {
  const base = spec.startsWith("@/") ? join(SRC, spec.slice(2)) : spec.startsWith(".") ? resolve(dirname(from), spec) : null;
  if (!base) return null;
  return [`${base}.ts`, `${base}.tsx`, join(base, "index.ts")].find(existsSync) ?? null;
}

/** Static (non-type) import closure of a source file, following only repo-local modules. */
function closure(entry: string): { files: Set<string>; packages: Set<string> } {
  const files = new Set<string>(), packages = new Set<string>(), stack = [entry];
  while (stack.length) {
    const file = stack.pop()!;
    if (files.has(file)) continue;
    files.add(file);
    const text = readFileSync(file, "utf8");
    for (const m of text.matchAll(/(?:^|\n)\s*(?:import|export)\s+(?!type\b)[^;]*?from\s+"([^"]+)"|import\s*\(\s*"([^"]+)"\s*\)/g)) {
      const spec = m[1] ?? m[2];
      const local = resolveImport(file, spec);
      if (local) stack.push(local);
      else if (!spec.startsWith(".") && !spec.startsWith("@/")) packages.add(spec);
    }
  }
  return { files, packages };
}

function offenders(entry: string) {
  const { files, packages } = closure(entry);
  const names = [...files].map((f) => f.replace(`${SRC}/`, "")).concat([...packages]);
  return names.filter((n) => FORBIDDEN.some((bad) => n.includes(bad)));
}

describe("P0 import boundary: approval/dispatch path stays free of the scan/AI worker", () => {
  it("dispatch.ts does not reach the image acquisition/RSS/editor modules", () => {
    expect(offenders(join(SRC, "lib/sports-news/dispatch.ts"))).toEqual([]);
  });
  it("delivery-worker.ts (approved delivery) does not reach the scan pipeline", () => {
    expect(offenders(join(SRC, "lib/sports-news/delivery-worker.ts"))).toEqual([]);
  });
  it("the publish server action (imported by approval/post pages) does not reach the scan pipeline", () => {
    expect(offenders(join(SRC, "app/_actions/content/publish.ts"))).toEqual([]);
  });
  it("sanity: the full scan worker still reaches the image QC modules (the closure walker works)", () => {
    expect(offenders(join(SRC, "lib/sports-news/worker.ts")).length).toBeGreaterThan(0);
  });
  it("the delivery path keeps the fail-closed image gate and claim/lease semantics", () => {
    const text = readFileSync(join(SRC, "lib/sports-news/delivery-worker.ts"), "utf8");
    expect(text).toContain("requireRssImage");
    expect(text).toContain("claim_social_deliveries");
    expect(text).toContain("DISPATCH_TIME_BUDGET_MS");
    expect(text).toContain("DELIVERY_MAX_ROUNDS");
    expect(text).toContain("readAutomationMode");
  });
});

describe("IPL trace config", () => {
  const pkg = JSON.parse(readFileSync(resolve(SRC, "../package.json"), "utf8")) as { dependencies: Record<string, string> };
  const excludes = nextConfig.outputFileTracingExcludes?.["/*"] ?? [];

  it("no ONNX/Transformers/SigLIP dependency or native tracing include remains; root sharp stays", () => {
    expect(Object.keys(pkg.dependencies).filter((name) => /onnx|transformers|siglip/i.test(name))).toEqual([]);
    expect(pkg.dependencies.sharp).toBeTruthy();
    expect(nextConfig.outputFileTracingIncludes ?? {}).toEqual({});
    expect(existsSync(resolve(SRC, "../.npmrc"))).toBe(false);
  });
  it("excludes only musl sharp/libvips, never the glibc linux-x64 ones (Vercel runs glibc)", () => {
    expect(excludes.length).toBeGreaterThan(0);
    for (const glob of excludes) {
      expect(glob).toContain("linuxmusl-x64");
      expect(glob).not.toContain("huggingface");
    }
  });
});
