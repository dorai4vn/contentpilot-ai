import { describe, expect, it } from "vitest";

import { feedKey, sportsFeeds } from "./sources";
import { isDuplicateSource, isPrivateAddress, validateSourceUrl } from "./source-url";

describe("validateSourceUrl (CP02.1)", () => {
  it("accepts a plain https feed and normalises it", () => {
    const result = validateSourceUrl("  https://Example.COM/rss/feed.xml#top ");
    expect(result).toEqual({ ok: true, url: "https://example.com/rss/feed.xml", key: feedKey("https://example.com/rss/feed.xml") });
  });
  it.each([
    ["http://example.com/f.xml", "not_https"], ["ftp://example.com/f", "not_https"], ["javascript:alert(1)", "not_https"],
    ["https://user:pw@example.com/f", "credentials"], ["https://user@example.com/f", "credentials"], ["https://example.com:8443/f", "port"],
    ["https://localhost/f", "host"], ["https://127.0.0.1/f", "private_host"], ["https://2130706433/f", "private_host"], ["https://0x7f.1/f", "private_host"],
    ["https://[::1]/f", "private_host"], ["https://169.254.169.254/latest", "private_host"], ["https://10.0.0.5/f", "private_host"],
    ["https://printer.local/f", "private_host"], ["https://db.internal/f", "private_host"], ["https://intranet/f", "host"],
    ["https://exa mple.com/f", "invalid"], ["", "invalid"], ["not a url", "invalid"], [`https://example.com/${"a".repeat(200)}`, "invalid"],
  ])("rejects %s", (input, reason) => {
    const result = validateSourceUrl(input);
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.reason).toBe(reason);
  });
});

describe("duplicates", () => {
  it("rejects built-in URLs and existing keys, but allows keeping a source's own key when editing", () => {
    expect(isDuplicateSource(feedKey(sportsFeeds[0].url), [])).toBe(true);
    expect(isDuplicateSource("aaaaaaaa", ["aaaaaaaa"])).toBe(true);
    expect(isDuplicateSource("aaaaaaaa", ["aaaaaaaa"], "aaaaaaaa")).toBe(false);
    expect(isDuplicateSource("bbbbbbbb", ["aaaaaaaa"])).toBe(false);
  });
  it("treats trailing fragments as the same source", () => {
    const a = validateSourceUrl("https://example.com/f.xml#a"), b = validateSourceUrl("https://EXAMPLE.com/f.xml");
    expect(a.ok && b.ok && a.key === b.key).toBe(true);
  });
});

describe("isPrivateAddress", () => {
  it.each([
    "0.0.0.0", "10.1.2.3", "100.64.0.1", "127.0.0.1", "169.254.169.254", "172.16.0.1", "172.31.255.255", "192.168.1.1", "198.18.0.1", "224.0.0.1", "255.255.255.255",
    "::", "::1", "fe80::1", "fc00::1", "fd12:3456::1", "ff02::1", "::ffff:127.0.0.1", "::ffff:7f00:1", "::ffff:10.0.0.1", "64:ff9b::7f00:1", "2001:db8::1", "2002:7f00:1::1", "garbage", "",
  ])("blocks %s", (address) => expect(isPrivateAddress(address)).toBe(true));
  it.each(["8.8.8.8", "1.1.1.1", "172.32.0.1", "100.63.0.1", "93.184.216.34", "2606:4700:4700::1111", "::ffff:8.8.8.8"])("allows public %s", (address) => expect(isPrivateAddress(address)).toBe(false));
});
