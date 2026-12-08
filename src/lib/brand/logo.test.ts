import { readFileSync } from "node:fs";
import sharp from "sharp";
import { describe, expect, it } from "vitest";

import logo from "./logo-geometry.json";

describe("brand logo assets", () => {
  const svg = readFileSync("src/app/icon.svg", "utf8");

  it("icon.svg reuses the canonical geometry and has no background rect", () => {
    for (const d of logo.paths) expect(svg).toContain(`d="${d}"`);
    expect(svg).not.toContain("<rect");
    expect(svg).not.toContain("#141517");
  });

  it("favicon.ico holds 16/32/48 PNG images with transparent corners and blue body", async () => {
    const ico = readFileSync("src/app/favicon.ico");
    expect(ico.readUInt16LE(2)).toBe(1);
    const count = ico.readUInt16LE(4);
    expect(count).toBe(3);
    const found: number[] = [];
    for (let i = 0; i < count; i++) {
      const e = 6 + i * 16;
      const size = ico.readUInt8(e) || 256;
      const len = ico.readUInt32LE(e + 8);
      const off = ico.readUInt32LE(e + 12);
      const { data, info } = await sharp(ico.subarray(off, off + len)).raw().toBuffer({ resolveWithObject: true });
      expect(info.width).toBe(size);
      expect(info.channels).toBe(4);
      const px = (x: number, y: number) => Array.from(data.subarray((y * size + x) * 4, (y * size + x) * 4 + 4));
      for (const [x, y] of [[0, 0], [size - 1, 0], [0, size - 1], [size - 1, size - 1]]) expect(px(x, y)[3]).toBe(0);
      const mid = px(size >> 1, Math.round(size * 0.55));
      expect(mid[3]).toBeGreaterThan(200);
      expect(mid[2]).toBeGreaterThan(220);
      expect(mid[0]).toBeLessThan(120);
      found.push(size);
    }
    expect(found).toEqual([16, 32, 48]);
  });
});
