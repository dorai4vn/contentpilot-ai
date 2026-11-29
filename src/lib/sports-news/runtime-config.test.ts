import { describe, expect, it } from "vitest";

import nextConfig from "../../../next.config";

describe("FN11-A3 runtime tracing", () => {
  it("includes onnxruntime native linux/x64 libs for the worker route and the smoke-only route (nothing else)", () => {
    const includes = nextConfig.outputFileTracingIncludes ?? {};
    expect(Object.keys(includes)).toEqual(["/api/cron/sports-news", "/api/smoke/siglip"]);
    expect(includes["/api/cron/sports-news"]).toContain("./node_modules/onnxruntime-node/bin/napi-v3/linux/x64/**");
  });
});
