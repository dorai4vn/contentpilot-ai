import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import OpenAI from "openai";
import { AUDIT_PROVIDER_CAP, AuditCapReached, AuditHalted, auditStory, classifyProviderError, createCountedProvider, probeVerdict, runAudit } from "./fn11-audit";
import type { SportsNewsItem } from "./feeds";

/**
 * D3 offline diagnostic. Uses the REAL installed OpenAI SDK (v7) + the REAL createCountedProvider + REAL writeSportsDraft,
 * with an injected SYNTHETIC `fetch` (no network, dummy key). Responses are synthetic, NOT model output.
 */
const DUMMY_KEY = "sk-dummy-offline-key-0000000000";
const item: SportsNewsItem = { source: "synthetic", url: "https://example.test/a", title: "Arsenal thắng Man City 2-1", summary: "Arsenal thắng Man City 2-1 tại Premier League với hai bàn của Saka.", publishedAt: 1 };
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const goodDraft = { title: "Arsenal hạ Man City", body: "Arsenal thắng Man City 2-1 tại Premier League. Saka ghi hai bàn.", photoSubject: "Arsenal", matchPhoto: null };
const ok = () => json(200, { id: "x", choices: [{ index: 0, message: { role: "assistant", content: JSON.stringify(goodDraft) } }], usage: { prompt_tokens: 120, completion_tokens: 60, total_tokens: 180 } });
const setup = (impl: (url?: unknown, init?: { signal?: AbortSignal }) => Promise<Response>, cap?: number) => {
  const fetchMock = vi.fn(impl);
  const client = new OpenAI({ apiKey: DUMMY_KEY, maxRetries: 0, timeout: 500, fetch: fetchMock as never });
  return { fetchMock, counted: createCountedProvider({ client, model: "synthetic-model" }, cap) };
};
// Every image dependency is injected, so auditStory can never reach Wikimedia / any real network (root cause of the D4a CI timeout:
// with only findSource mocked, a draft with photoSubject fell through to the REAL findSportsPostPhoto => live Commons requests).
const noImage = { findSource: vi.fn(async () => null) as never, findFallback: vi.fn(async () => null) as never, validateFallback: vi.fn(async () => null) as never, square: vi.fn(async () => { throw new Error("unexpected square"); }) as never };
// Global fetch is poisoned: only the SDK's injected synthetic fetch may be used. Any other network attempt fails the test.
const unexpectedNetwork: string[] = [];
beforeEach(() => { unexpectedNetwork.length = 0; vi.stubGlobal("fetch", (async (u: unknown) => { unexpectedNetwork.push(String(u)); throw new Error("unexpected network access in offline test"); }) as never); });
afterEach(() => { vi.unstubAllGlobals(); expect(unexpectedNetwork).toEqual([]); });
const story = { ...item, kind: "match" as const };

describe("root cause: detached `this` is NOT the failure (real SDK, synthetic success)", () => {
  it("the counted wrapper reaches the SDK, sends exactly one request and parses a synthetic success through writeSportsDraft", async () => {
    const { fetchMock, counted } = setup(async () => ok());
    const r = await auditStory(1, story, counted.provider, noImage);
    expect(r.caption.status).toBe("generated");
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(counted.attempts).toEqual([expect.objectContaining({ n: 1, ok: true, promptTokens: 120, completionTokens: 60 })]);
    const [, init] = fetchMock.mock.calls[0] as unknown as [string, { body: string }];
    expect(init.body).toContain("synthetic-model");
  });
  it("SDK errors always have name === 'Error' (why the first audit report was useless); class is on the constructor", async () => {
    const { counted } = setup(async () => json(401, { error: { message: "bad key sk-secret-leak", type: "invalid_request_error", code: "invalid_api_key" } }));
    const err = await counted.provider.client.chat.completions.create({ model: "m", messages: [] }).catch((e: unknown) => e) as Error;
    expect(err.name).toBe("Error");
    expect(err.constructor.name).toBe("AuthenticationError");
    expect(counted.attempts[0]!.error).toBe("AuthenticationError"); // no longer the opaque "Error"
  });
});

describe("safe classification of provider failures (real SDK errors from synthetic HTTP)", () => {
  const cases: [string, number, unknown, Record<string, unknown>][] = [
    ["401", 401, { error: { message: "m", type: "invalid_request_error", code: "invalid_api_key" } }, { errorClass: "AuthenticationError", status: 401, code: "invalid_api_key", category: "auth", systemic: true }],
    ["403", 403, { error: { message: "m", code: "unsupported_country_region_territory" } }, { errorClass: "PermissionDeniedError", status: 403, category: "permission", systemic: true }],
    ["404 model", 404, { error: { message: "m", type: "invalid_request_error", code: "model_not_found" } }, { errorClass: "NotFoundError", status: 404, code: "model_not_found", category: "not_found", systemic: true }],
    ["429 insufficient_quota", 429, { error: { message: "m", type: "insufficient_quota", code: "insufficient_quota" } }, { errorClass: "RateLimitError", status: 429, code: "insufficient_quota", category: "quota", systemic: true }],
    ["429 rate limit", 429, { error: { message: "m", type: "requests", code: "rate_limit_exceeded" } }, { errorClass: "RateLimitError", status: 429, category: "rate_limit", systemic: false }],
    ["400", 400, { error: { message: "m", type: "invalid_request_error", code: "unsupported_parameter" } }, { errorClass: "BadRequestError", status: 400, code: "unsupported_parameter", category: "bad_request", systemic: false }],
    ["500", 500, { error: { message: "m" } }, { errorClass: "InternalServerError", status: 500, category: "server", systemic: false }],
  ];
  for (const [name, status, body, expected] of cases) {
    it(`${name} => stage provider_http, allowlisted fields only, exactly 1 request (no retry)`, async () => {
      const { fetchMock, counted } = setup(async () => json(status, body));
      const r = await auditStory(1, story, counted.provider, noImage);
      expect(fetchMock).toHaveBeenCalledTimes(1);
      expect(r.caption.status).toBe("provider_error");
      expect(r.caption.stage).toBe("provider_http");
      expect(r.caption.errorInfo).toMatchObject({ stage: "provider_http", ...expected });
      expect(counted.attempts[0]!.errorInfo).toMatchObject(expected);
      expect(JSON.stringify([r.caption, counted.attempts])).not.toMatch(/sk-|Bearer|authorization|"m"/i);
    });
  }
  it("unknown provider code is dropped (not echoed)", () => {
    expect(classifyProviderError(Object.assign(new Error("x"), { status: 400, code: "weird_sk-abc_code" })).code).toBeNull();
    expect(classifyProviderError("string")).toMatchObject({ errorClass: "UnknownError", status: null, category: "other" });
  });
  it("connection failure and timeout are distinguished from HTTP errors", async () => {
    const conn = setup(async () => { throw new TypeError("fetch failed: ECONNREFUSED secret-host"); });
    const rc = await auditStory(1, story, conn.counted.provider, noImage);
    expect(rc.caption.errorInfo).toMatchObject({ stage: "provider_connection", errorClass: "APIConnectionError", category: "connection", status: null });
    expect(JSON.stringify(rc.caption)).not.toContain("secret-host");
    vi.useFakeTimers(); // production askEditor sets a 20s per-request timeout; fake clock avoids a real 20s wait
    const slow = setup((_u, init) => new Promise<Response>((_res, rej) => init?.signal?.addEventListener("abort", () => rej(Object.assign(new Error("aborted"), { name: "AbortError" }))))); // never resolves => SDK timeout
    const pending = auditStory(1, story, slow.counted.provider, noImage);
    await vi.advanceTimersByTimeAsync(21_000);
    vi.useRealTimers();
    const rt = await pending;
    expect(rt.caption.errorInfo).toMatchObject({ stage: "provider_timeout", errorClass: "APIConnectionTimeoutError", category: "timeout" });
    expect(slow.fetchMock).toHaveBeenCalledTimes(1);
  });
});

describe("local failures are not reported as provider failures", () => {
  it("malformed JSON from a successful provider call => local_error, attempt ok=true", async () => {
    const { counted } = setup(async () => json(200, { choices: [{ index: 0, message: { role: "assistant", content: "not json" } }], usage: { prompt_tokens: 1, completion_tokens: 1 } }));
    const r = await auditStory(1, story, counted.provider, noImage);
    expect(r.caption.status).toBe("local_error");
    expect(r.caption.stage).toBe("local_parse_or_validation");
    expect(counted.attempts[0]).toMatchObject({ ok: true });
    expect(counted.attempts[0]!.errorInfo).toBeUndefined();
  });
  it("schema-invalid JSON => local_error (schema_invalid with allowlisted issues), empty content => local_error", async () => {
    const bad = setup(async () => json(200, { choices: [{ index: 0, message: { role: "assistant", content: "{\"title\":1}" } }] }));
    expect((await auditStory(1, story, bad.counted.provider, noImage)).caption).toMatchObject({ status: "local_error", guardReason: "schema_invalid", schemaIssues: expect.arrayContaining([expect.objectContaining({ path: "title", code: "invalid_type" })]) });
    const empty = setup(async () => json(200, { choices: [{ index: 0, message: { role: "assistant", content: "" } }] }));
    expect((await auditStory(1, story, empty.counted.provider, noImage)).caption.status).toBe("local_error");
  });
});

describe("hard cap, no retries, systemic halt, run status", () => {
  it("never exceeds 20 real requests; the 21st throws AuditCapReached before fetch", async () => {
    let n = 0;
    const { fetchMock, counted } = setup(async () => json(500 + (n++ % 3), { error: { message: "m" } })); // rotating => not systemic
    for (let i = 0; i < AUDIT_PROVIDER_CAP; i++) await counted.provider.client.chat.completions.create({ model: "m", messages: [] }).catch(() => undefined);
    await expect(counted.provider.client.chat.completions.create({ model: "m", messages: [] })).rejects.toBeInstanceOf(AuditCapReached);
    expect(fetchMock).toHaveBeenCalledTimes(20);
  });
  it("systemic auth failure halts after the FIRST attempt; later stories send no request", async () => {
    const { fetchMock, counted } = setup(async () => json(401, { error: { message: "m", code: "invalid_api_key" } }));
    const articles = Array.from({ length: 6 }, (_, i) => ({ ...item, url: `https://example.test/${i}`, title: `Arsenal thắng Chelsea ${i}`, publishedAt: 100 - i }));
    const real = { client: counted.provider.client, model: "synthetic-model" };
    // run through runAudit with a pre-built wrapper-free provider: use the real client directly
    const direct = new OpenAI({ apiKey: DUMMY_KEY, maxRetries: 0, fetch: fetchMock as never });
    const r = await runAudit(articles, { client: direct, model: real.model }, noImage);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    if (r.status === "BLOCKED") throw new Error("unexpected");
    expect(r.status).toBe("INCOMPLETE");
    expect(r.incompleteReasons).toEqual(expect.arrayContaining(["zero_provider_successes", expect.stringMatching(/^halted_systemic_failure:provider_http:AuthenticationError:401/)]));
    expect(r.results).toHaveLength(6); // partial/complete per-story results are still returned for persistence
    expect(r.results.filter((x) => x.caption.status === "halted")).toHaveLength(5);
    expect(r.summary.errorBreakdown).toEqual([{ signature: "provider_http/AuthenticationError/401/invalid_api_key/auth", count: 1 }]);
    await expect(counted.provider.client.chat.completions.create({ model: "m", messages: [] }).catch((e) => e)).resolves.not.toBeInstanceOf(AuditHalted);
  });
  it("3 identical non-systemic failures in a row also halt (no wasting attempts)", async () => {
    const { fetchMock, counted } = setup(async () => json(500, { error: { message: "m" } }));
    for (let i = 0; i < 3; i++) await counted.provider.client.chat.completions.create({ model: "m", messages: [] }).catch(() => undefined);
    await expect(counted.provider.client.chat.completions.create({ model: "m", messages: [] })).rejects.toBeInstanceOf(AuditHalted);
    expect(fetchMock).toHaveBeenCalledTimes(3);
  });
  it("zero articles => INCOMPLETE (never COMPLETE); synthetic successes => COMPLETE", async () => {
    const { counted } = setup(async () => ok());
    const empty = await runAudit([], counted.provider, noImage);
    expect(empty).toMatchObject({ status: "INCOMPLETE", incompleteReasons: expect.arrayContaining(["zero_articles_audited"]) });
    const good = setup(async () => ok());
    const full = await runAudit([item], { client: new OpenAI({ apiKey: DUMMY_KEY, maxRetries: 0, fetch: good.fetchMock as never }), model: "m" }, noImage);
    expect(full).toMatchObject({ status: "COMPLETE", incompleteReasons: [] });
  });
});

describe("D4c: caption schema validation (synthetic SDK responses; NOT real model output)", () => {
  const reply = (content: unknown, extra: Record<string, unknown> = {}, message: Record<string, unknown> = {}) =>
    json(200, { id: "x", choices: [{ index: 0, finish_reason: "stop", ...extra, message: { role: "assistant", content: typeof content === "string" ? content : JSON.stringify(content), ...message } }], usage: { prompt_tokens: 10, completion_tokens: 5 } });
  const run = async (res: () => Response) => {
    const { fetchMock, counted } = setup(async () => res());
    const r = await auditStory(1, story, counted.provider, noImage);
    return { r, fetchMock, counted };
  };
  const SECRET = "SECRET-VALUE-123";

  it("sends strict structured output (json_schema, all 4 keys required, no extra keys) and still parses a valid draft", async () => {
    const { r, fetchMock, counted } = await run(() => reply(goodDraft));
    expect(r.caption.status).toBe("generated");
    const body = JSON.parse((fetchMock.mock.calls[0] as unknown as [string, { body: string }])[1].body);
    expect(body.response_format).toMatchObject({ type: "json_schema", json_schema: { strict: true, schema: { additionalProperties: false, required: ["title", "body", "photoSubject", "matchPhoto"] } } });
    expect(body.messages[0].content).toContain('"matchPhoto"');
    expect(probeVerdict(counted.attempts, r.caption)).toBe("CAPTION_VALID");
  });
  it("valid draft with matchPhoto object is accepted", async () => {
    const { r } = await run(() => reply({ ...goodDraft, matchPhoto: { opponent: "Man City", playedOn: "2026-11-01" } }));
    expect(r.caption.status).toBe("generated");
  });
  const invalid: [string, unknown, { path: string; code: string; got: string }][] = [
    ["missing photoSubject", { title: "T", body: "B", matchPhoto: null }, { path: "photoSubject", code: "invalid_type", got: "missing" }],
    ["missing matchPhoto", { title: "T", body: "B", photoSubject: null }, { path: "matchPhoto", code: "invalid_type", got: "missing" }],
    ["null title", { ...goodDraft, title: null }, { path: "title", code: "invalid_type", got: "null" }],
    ["number body", { ...goodDraft, body: 5 }, { path: "body", code: "invalid_type", got: "number" }],
    ["empty photoSubject string", { ...goodDraft, photoSubject: "" }, { path: "photoSubject", code: "too_small", got: "string" }],
    ["title too long", { ...goodDraft, title: "x".repeat(81) }, { path: "title", code: "too_big", got: "string" }],
    ["bad playedOn", { ...goodDraft, matchPhoto: { opponent: "A", playedOn: "unknown" } }, { path: "matchPhoto.playedOn", code: "invalid_format", got: "string" }],
    ["extra key", { ...goodDraft, [SECRET]: SECRET }, { path: "(root)", code: "unrecognized_keys", got: "object" }],
  ];
  for (const [name, content, expected] of invalid) {
    it(`${name} => local_error/schema_invalid with allowlisted issue only; provider attempt stays ok=true; 1 request`, async () => {
      const { r, fetchMock, counted } = await run(() => reply(content));
      expect(fetchMock).toHaveBeenCalledTimes(1);
      expect(r.caption).toMatchObject({ status: "local_error", stage: "local_parse_or_validation", guardReason: "schema_invalid" });
      expect(r.caption.schemaIssues).toContainEqual(expected);
      expect(counted.attempts[0]).toMatchObject({ ok: true });
      expect(JSON.stringify(r.caption)).not.toContain(SECRET);
      expect(probeVerdict(counted.attempts, r.caption)).toBe("PROVIDER_OK_CAPTION_INVALID");
    });
  }
  it("issue list is bounded and never echoes values", async () => {
    const { r } = await run(() => reply({ title: SECRET, body: SECRET, photoSubject: 1, matchPhoto: 2, a: 1, b: 2 }));
    expect(r.caption.schemaIssues!.length).toBeLessThanOrEqual(8);
    expect(JSON.stringify(r.caption)).not.toContain(SECRET);
  });
  it("malformed JSON, truncation (finish_reason=length), refusal and empty content are distinguished", async () => {
    expect((await run(() => reply("{not json"))).r.caption).toMatchObject({ status: "local_error", guardReason: "malformed_json", schemaIssues: [] });
    expect((await run(() => reply("{\"title\":\"x", { finish_reason: "length" }))).r.caption).toMatchObject({ guardReason: "truncated", finishReason: "length" });
    expect((await run(() => reply(null as never, {}, { content: null, refusal: "I cannot help" }))).r.caption).toMatchObject({ guardReason: "refusal" });
    expect(JSON.stringify((await run(() => reply(null as never, {}, { content: null, refusal: SECRET }))).r.caption)).not.toContain(SECRET);
    expect((await run(() => reply(""))).r.caption).toMatchObject({ guardReason: "empty_content" });
  });
  it("valid schema but failing quality guard is guard_rejected, not a schema error; no image fallback network", async () => {
    const { r } = await run(() => reply({ ...goodDraft, body: "Nội dung RSS cho biết Arsenal thắng Man City 3-0." }));
    expect(r.caption.status).toBe("guard_rejected");
    expect(r.caption.guardReason).toBe("meta_language");
    expect(r.caption.schemaIssues).toBeUndefined();
  });
  it("provider failure is still PROVIDER_FAILED and retries stay 0", async () => {
    const { r, fetchMock, counted } = await run(() => json(500, { error: { message: "m" } }));
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(probeVerdict(counted.attempts, r.caption)).toBe("PROVIDER_FAILED");
  });
});

describe("D4e: guard rejection is surfaced with bounded numeric detail through the real SDK synthetic path", () => {
  it("D4f: a schema-valid draft with an invented number => generated + separate numeric-only warning (not guard_rejected), one request, no retry", async () => {
    const draft = { title: "Arsenal hạ Man City", body: "Arsenal thắng Man City 2-1 và có thêm 3 điểm quý giá.", photoSubject: null, matchPhoto: null };
    const { fetchMock, counted } = setup(async () => json(200, { id: "x", choices: [{ index: 0, finish_reason: "stop", message: { role: "assistant", content: JSON.stringify(draft) } }], usage: { prompt_tokens: 100, completion_tokens: 40, total_tokens: 140 } }));
    const r = await auditStory(1, story, counted.provider, noImage);
    expect(r.caption.status).toBe("generated");
    expect(r.caption.guardReason).toBeUndefined();
    expect(r.caption.guardDetail).toBeUndefined();
    expect(r.caption.warnings).toHaveLength(1);
    expect(r.caption.warnings![0].reason).toBe("ungrounded_number");
    expect(r.caption.warnings![0].detail.offending).toEqual(["3"]);
    expect([...r.caption.warnings![0].detail.offending, ...r.caption.warnings![0].detail.source].join("")).not.toMatch(/[^0-9.]/);
    expect(r.caption.body).toContain("quý giá");
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });
  it("the request body sent to the provider carries NO publishedAt/timestamp (metadata cannot induce dates)", async () => {
    const { fetchMock, counted } = setup(async () => ok());
    await auditStory(1, story, counted.provider, noImage);
    const [, init] = fetchMock.mock.calls[0] as unknown as [string, { body: string }];
    const user = (JSON.parse(init.body) as { messages: { role: string; content: string }[] }).messages.find((m) => m.role === "user")!.content;
    expect(Object.keys(JSON.parse(user)).sort()).toEqual(["source", "summary", "title"]);
  });
});
