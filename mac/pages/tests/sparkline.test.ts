import { describe, expect, it } from "vitest";
import { SPARKLINE_MAX_POINTS, sparklinePoints } from "@/components/nova/ui";

describe("sparkline points", () => {
  it("leaves a short window as it is", () => {
    const values = [3, 5, 2];
    const out = sparklinePoints(values);
    expect(out).toEqual(values);
    expect(out).not.toBe(values);
  });

  it("returns nothing when there are no readings", () => {
    expect(sparklinePoints([])).toEqual([]);
  });

  it("spreads a long window evenly over at most 120 points with the newest last", () => {
    const values = Array.from({ length: 900 }, (_, i) => i + 1);
    const out = sparklinePoints(values);

    expect(out.length).toBe(SPARKLINE_MAX_POINTS);
    expect(out.length).toBeLessThanOrEqual(120);
    expect(out.at(-1)).toBe(900);
    expect(out[0]).toBeGreaterThanOrEqual(1);
    expect(out[0]).toBeLessThanOrEqual(8);
    expect(out[0]).toBeLessThan(out[60]);
    expect(out[60]).toBeLessThan(out[118]);
    expect(new Set(out).size).toBe(out.length);
  });

  it("keeps the peak of each group and still ends with the newest reading", () => {
    const values = new Array(600).fill(10);
    values[300] = 99;
    values[598] = 77;
    values[599] = 4;
    const out = sparklinePoints(values);

    expect(out.length).toBe(120);
    expect(out).toContain(99);
    expect(out).toContain(77);
    expect(out.at(-1)).toBe(4);
  });

  it("can draw fewer points when asked", () => {
    expect(sparklinePoints([1, 9, 2, 8, 3, 7, 4, 6, 5, 0], 4)).toEqual([9, 8, 6, 0]);
  });
});
