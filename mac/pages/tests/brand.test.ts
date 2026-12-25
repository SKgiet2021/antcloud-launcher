import { describe, expect, it } from "vitest";
import { wheelPhase } from "@/components/nova/Odometer";
import { rigLabel } from "@/lib/nova/format";

describe("odometer carry physics", () => {
  it("holds every higher wheel on its own digit at the final reading", () => {
    expect(wheelPhase(8760, 3)).toBeCloseTo(8, 6);
    expect(wheelPhase(8760, 2)).toBeCloseTo(7, 6);
    expect(wheelPhase(8760, 1)).toBeCloseTo(6, 6);
    expect(wheelPhase(8760, 0)).toBeCloseTo(0, 6);
  });

  it("only advances a higher wheel while the lower digits pass nine", () => {
    expect(wheelPhase(8769.5, 1)).toBeCloseTo(6.5, 6);
    expect(wheelPhase(8769.9, 2)).toBeCloseTo(7, 6);
    expect(wheelPhase(8799, 2)).toBeCloseTo(7.9, 6);
    expect(wheelPhase(8999, 3)).toBeCloseTo(8.99, 6);
  });

  it("turns the units wheel continuously", () => {
    expect(wheelPhase(0.5, 0)).toBeCloseTo(0.5, 6);
    expect(wheelPhase(8759.9, 0)).toBeCloseTo(9.9, 6);
  });
});

describe("rig label", () => {
  it("uses the account first name", () => {
    expect(rigLabel({ accountName: "Ethernet" }, "Unknown")).toBe("Ethernet's Gaming RIG");
    expect(rigLabel({ accountName: "Chris" }, "Unknown")).toBe("Chris' Gaming RIG");
  });

  it("falls back to the machine name, then a neutral label", () => {
    expect(rigLabel(null, "ANTCLOU-SAMPLE1")).toBe("ANTCLOU-SAMPLE1");
    expect(rigLabel(null, "Unknown")).toBe("Your Gaming RIG");
  });
});
