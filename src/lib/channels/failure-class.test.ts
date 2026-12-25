import { describe, expect, it } from "vitest";

import { classifyChannelFailure } from "./failure-class";

describe("classifyChannelFailure", () => {
  it.each([
    [{ ok: true, externalId: "1" }, null],
    [{ ok: false, code: "unauthorized", retryable: false, status: 401 }, "E1"],
    [{ ok: false, code: "unauthorized", retryable: false }, "E1"],
    [{ ok: false, code: "invalid_target", retryable: false }, "E2"],
    [{ ok: false, code: "content_rejected", retryable: false, status: 404 }, "E2"],
    [{ ok: false, code: "rate_limited", retryable: true, status: 429, retryAfterSeconds: 5 }, "E3"],
    [{ ok: false, code: "delivery_unconfirmed", retryable: false, status: 503 }, "E4"],
    [{ ok: false, code: "delivery_unconfirmed", retryable: false }, "E4"],
    [{ ok: false, code: "network_error", retryable: true }, "E4"],
    [{ ok: false, code: "content_rejected", retryable: false, status: 400 }, "E5"],
  ] as const)("%j => %s", (outcome, expected) => {
    expect(classifyChannelFailure(outcome)).toBe(expected);
  });
});
