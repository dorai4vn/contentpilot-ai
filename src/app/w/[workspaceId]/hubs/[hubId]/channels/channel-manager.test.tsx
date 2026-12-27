import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

vi.mock("./actions", () => Object.fromEntries(["bulkChannelsAction", "channelEnabledAction", "createChannelAction", "createGroupAction", "facebookReviewAction", "fanoutCapAction",
  "grantAccessAction", "groupMembersAction", "groupStatusAction", "healthCheckAction", "renameChannelAction", "renameGroupAction", "revokeAccessAction",
  "revokeCredentialAction", "saveCredentialAction"].map((n) => [n, vi.fn()])));
vi.mock("next/link", () => ({ default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => <a href={href} {...rest}>{children}</a> }));

import type { Channel } from "@/lib/channels/queries";
import { ChannelManager } from "./channel-manager";

const base: Channel = {
  id: "c1", platform: "telegram", name: "TG", targetRef: "-1001", status: "active", enabled: false, credentialStatus: "active", credentialVersion: 1,
  healthStatus: "ok", healthCode: null, identityStatus: "ok", targetStatus: "ok", publishPermission: "indicated", lastHealthAt: null,
};
const render = (channels: Channel[], isOwner: boolean, canManage = true, facebookReview: boolean | null = false) => renderToStaticMarkup(
  <ChannelManager workspaceId="w" hubId="h" channels={channels} groups={[]} canManage={canManage} keyConfigured page={1} hasMore={false}
    platform={null} groupId={null} isOwner={isOwner} enabledCount={3} facebookReview={facebookReview} />);

describe("ChannelManager multi-channel controls (P4)", () => {
  it("shows the real send state and an Owner-only switch per active channel", () => {
    const html = render([{ ...base, enabled: true }, { ...base, id: "c2", name: "DC", platform: "discord" }], true);
    expect(html).toContain("Đang bật gửi");
    expect(html).toContain("Đang tắt");
    expect(html.match(/data-testid="channel-send-switch"/g)).toHaveLength(2);
    expect(html).toContain("Tắt gửi");
    expect(html).toContain("Bật gửi");
    expect(html).toContain('data-testid="fanout-cap-form"');
    expect(html).toContain("HUB này đang bật 3 kênh");
  });
  it("hides the switch and the cap form from a non-Owner manager", () => {
    const html = render([base], false);
    expect(html).not.toContain('data-testid="channel-send-switch"');
    expect(html).not.toContain('data-testid="fanout-cap-form"');
  });
  it("explains an auto-disabled channel (D3) and warns before enabling a Facebook Page", () => {
    const html = render([{ ...base, healthStatus: "failing", healthCode: "channel_unauthorized" }, { ...base, id: "f1", platform: "facebook", name: "FB" }], true);
    expect(html).toContain('data-testid="channel-auto-disabled"');
    expect(html).toContain("token bị từ chối");
    expect(html).toContain('data-testid="channel-facebook-warning"');
  });
  it("keeps an off switch for an archived channel that still sends, none for an archived one that is off", () => {
    const html = render([{ ...base, status: "archived", enabled: true }, { ...base, id: "c3", status: "archived" }], true);
    expect(html.match(/data-testid="channel-send-switch"/g)).toHaveLength(1);
    expect(html).toContain("Tắt gửi");
    expect(html).not.toContain("Bật gửi");
  });
  it("does not call an enabled channel auto-disabled", () => {
    const html = render([{ ...base, enabled: true, healthStatus: "failing", healthCode: "channel_unauthorized" }], true);
    expect(html).not.toContain('data-testid="channel-auto-disabled"');
  });
  it("shows the App Review form to the Owner only; a confirm box gates approval; no Facebook warning once approved", () => {
    const fb = { ...base, id: "f1", platform: "facebook" as const, name: "FB" };
    const pending = render([fb], true, true, false);
    expect(pending).toContain('data-testid="facebook-review-form"');
    expect(pending).toContain('data-testid="facebook-review-confirm"');
    expect(pending).toContain("Xác nhận App Review");
    expect(pending).toContain('data-testid="channel-facebook-warning"');
    const approved = render([fb], true, true, true);
    expect(approved).toContain("Bỏ xác nhận App Review");
    expect(approved).not.toContain('data-testid="facebook-review-confirm"');
    expect(approved).not.toContain('data-testid="channel-facebook-warning"');
    expect(render([fb], false, true, null)).not.toContain('data-testid="facebook-review-form"');
  });
});

describe("Facebook Connect (FB2)", () => {
  const html = (facebookConnect: boolean, canManage = true, facebookNotice: string | null = null) => renderToStaticMarkup(
    <ChannelManager workspaceId="w" hubId="h" channels={[]} groups={[]} canManage={canManage} keyConfigured page={1} hasMore={false}
      platform={null} groupId={null} facebookConnect={facebookConnect} facebookNotice={facebookNotice} />);
  it("offers one connect button to HUB managers and no Facebook option in the manual form", () => {
    const h = html(true);
    expect(h).toContain('href="/api/facebook/connect?ws=w&amp;hub=h"');
    const create = h.slice(h.indexOf('data-testid="channel-create-form"'));
    const select = create.slice(0, create.indexOf("</select>"));
    expect(select).not.toContain('value="facebook"');
    expect(select).toContain('value="telegram"');
  });
  it("explains a missing configuration and shows the callback notice", () => {
    const h = html(false, true, "Đã hủy kết nối Facebook.");
    expect(h).toContain('data-testid="facebook-connect-unconfigured"');
    expect(h).not.toContain("facebook-connect-button");
    expect(h).toContain("Đã hủy kết nối Facebook.");
  });
  it("hides it from viewers", () => {
    expect(html(true, false)).not.toContain('data-testid="facebook-connect"');
  });
});
