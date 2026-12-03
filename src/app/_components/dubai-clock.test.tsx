import { renderToStaticMarkup } from "react-dom/server";
import { expect, it } from "vitest";

import { DubaiClock } from "./dubai-clock";

it("server render is a hydration-safe placeholder with an accessible Dubai timezone tooltip", () => {
  const html = renderToStaticMarkup(<DubaiClock />);
  expect(html).toContain("--:--");
  expect(html).toContain("Asia/Dubai, UTC+4");
  expect(html).toContain('title="');
  expect(html).toContain('aria-label="');
});
