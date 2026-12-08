import { afterEach, beforeEach, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { resolveRoutedTarget } from "./control-target";

const W = "11111111-1111-4111-8111-111111111111", P = "22222222-2222-4222-8222-222222222222";
const LEGACY = "33333333-3333-4333-8333-333333333333", CH = "44444444-4444-4444-8444-444444444444", DEST = "55555555-5555-4555-8555-555555555555";

beforeEach(() => {
  vi.stubEnv("SPORTS_NEWS_WORKSPACE_ID", W); vi.stubEnv("SPORTS_NEWS_PROJECT_ID", P); vi.stubEnv("SPORTS_NEWS_TELEGRAM_DESTINATION_ID", LEGACY);
});
afterEach(() => vi.unstubAllEnvs());

const client = (route: unknown, dest: unknown = { data: { id: DEST }, error: null }) => ({
  rpc: vi.fn(async () => route),
  from: vi.fn(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => dest }) }) }) })),
}) as never;

it("legacy route (or no row) keeps the ENV destination", async () => {
  expect(await resolveRoutedTarget(client({ data: [{ route: "legacy", channel_id: null }], error: null }), W)).toMatchObject({ destinationId: LEGACY, route: "legacy" });
});

it("dynamic route targets the channel destination, never the legacy one", async () => {
  expect(await resolveRoutedTarget(client({ data: [{ route: "dynamic", channel_id: CH }], error: null }), W)).toMatchObject({ destinationId: DEST, route: "dynamic", channelId: CH });
});

it("fails closed (null, no legacy fallback) on read errors or a missing channel destination", async () => {
  expect(await resolveRoutedTarget(client({ data: null, error: { code: "x" } }), W)).toBeNull();
  expect(await resolveRoutedTarget(client({ data: [{ route: "dynamic", channel_id: CH }], error: null }, { data: null, error: null }), W)).toBeNull();
  expect(await resolveRoutedTarget(client({ data: [{ route: "dynamic", channel_id: null }], error: null }), W)).toBeNull();
});

it("returns null for another workspace", async () => {
  expect(await resolveRoutedTarget(client({ data: [], error: null }), "66666666-6666-4666-8666-666666666666")).toBeNull();
});
