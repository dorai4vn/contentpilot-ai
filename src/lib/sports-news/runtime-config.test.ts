import { describe, expect, it } from "vitest";

import nextConfig from "../../../next.config";

describe("FN11-A3 runtime tracing", () => {
  it("includes onnxruntime native linux/x64 libs for the worker route only", () => {
    const includes = nextConfig.outputFileTracingIncludes ?? {};
    expect(Object.keys(includes)).toEqual(["/api/cron/sports-news"]);
    const dir = "./node_modules/onnxruntime-node/bin/napi-v3/linux/x64/";
    expect(includes["/api/cron/sports-news"]).toEqual(expect.arrayContaining([
      `${dir}onnxruntime_binding.node`, `${dir}libonnxruntime.so.1`, `${dir}libonnxruntime_providers_shared.so`,
    ]));
  });
});
