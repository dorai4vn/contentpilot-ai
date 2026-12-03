import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

vi.mock("@/app/(auth)/actions", () => ({ signOut: vi.fn() }));
import { AppHeader } from "./app-header";

it("header places the Dubai clock directly before the theme control and keeps mobile labels collapsible", () => {
  const html = renderToStaticMarkup(<AppHeader email="a@b.c" />);
  const clock = html.indexOf('data-testid="dubai-clock"');
  const theme = html.indexOf('data-testid="theme-control"');
  expect(clock).toBeGreaterThan(-1);
  expect(theme).toBeGreaterThan(clock);
  expect(html).toContain("max-sm:sr-only");
});
