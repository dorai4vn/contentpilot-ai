import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

vi.mock("../actions", () => ({ addFacebookPagesAction: vi.fn() }));
vi.mock("next/link", () => ({ default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => <a href={href} {...rest}>{children}</a> }));

import { FacebookPicker } from "./picker";

describe("FacebookPicker (FB2)", () => {
  it("lets only eligible Pages be ticked and marks Pages already in the HUB", () => {
    const h = renderToStaticMarkup(<FacebookPicker workspaceId="w" hubId="h" sessionId="s" existing={["50000000002"]} pages={[
      { page_id: "50000000001", name: "Page A", eligible: true, reason: null },
      { page_id: "50000000002", name: "Page B", eligible: false, reason: "scope_missing" },
    ]} />);
    expect(h.match(/data-testid="facebook-picker-page"/g)).toHaveLength(2);
    expect(h).toMatch(/<input type="checkbox" class="[^"]*" aria-label="Chọn Page A"[^>]* checked=""/);
    expect(h).toMatch(/<input type="checkbox" disabled="" [^>]*aria-label="Chọn Page B"/);
    expect(h).toContain("Chưa cho phép quyền đăng bài cho Page này");
    expect(h).toContain("Đã có trong HUB");
  });
  it("explains an account without Pages", () => {
    expect(renderToStaticMarkup(<FacebookPicker workspaceId="w" hubId="h" sessionId="s" existing={[]} pages={[]} />)).toContain('data-testid="facebook-picker-empty"');
  });
});
