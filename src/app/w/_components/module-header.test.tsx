import { Radio } from "lucide-react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import { ModuleHeader, globalModuleCrumbs, hubModuleCrumbs } from "./module-header";

describe("ModuleHeader", () => {
  it("renders one H1, an icon box, an accessible breadcrumb with aria-current, description, actions and collapsed help", () => {
    const html = renderToStaticMarkup(
      <ModuleHeader icon={Radio} title="Quản lý kênh" titleTestId="t" description="Mô tả ngắn." actions={<button>Thêm</button>}
        breadcrumbs={[{ label: "A", href: "/a" }, { label: "Quản lý kênh" }]} help={{ summary: "Lưu ý", children: <p>Cảnh báo giữ nguyên</p> }} />,
    );
    expect(html.match(/<h1/g)).toHaveLength(1);
    expect(html).toContain('data-testid="module-icon"');
    expect(html).toContain('<nav aria-label="Đường dẫn"');
    expect(html).toContain('aria-current="page"');
    expect(html).toContain("Mô tả ngắn.");
    expect(html).toContain('data-testid="module-actions"');
    expect(html).toMatch(/<details class="module-help"(?![^>]*\sopen)/);
    expect(html).toContain("Cảnh báo giữ nguyên"); // safety/capability caveats stay in the DOM
  });
  it("omits optional slots and does not invent a breadcrumb", () => {
    const html = renderToStaticMarkup(<ModuleHeader icon={Radio} title="X" />);
    expect(html).not.toContain("module-breadcrumb");
    expect(html).not.toContain("module-actions");
    expect(html).not.toContain("module-help");
  });
  it("HUB breadcrumb uses the canonical HUB label; global modules never fake a HUB", () => {
    const legacy = hubModuleCrumbs("w1", { id: "h1", name: "legacy", inert: false }, "Thiết lập nội dung", "ctx");
    expect(legacy.map((c) => c.label)).toEqual(["Football HUB", "Thiết lập nội dung"]);
    expect(legacy[0]).toMatchObject({ href: "/w/w1/hubs/h1", testId: "ctx" });
    const tennis = hubModuleCrumbs("w1", { id: "h2", name: "Tennis", inert: true }, "Quản lý kênh");
    expect(tennis.map((c) => c.label)).toEqual(["Tennis", "Quản lý kênh"]);
    expect(tennis[0]).toMatchObject({ href: "/w/w1/hubs/h2" });
    expect(tennis[1].href).toBeUndefined(); // current page is not a link
    const global = globalModuleCrumbs({ id: "w1", name: "Workspace" }, "Newsroom");
    expect(global.map((c) => c.label)).toEqual(["Workspace", "Newsroom"]);
    expect(JSON.stringify(global)).not.toContain("HUB");
  });
});
