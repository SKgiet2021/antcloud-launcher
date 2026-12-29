import { describe, expect, it } from "vitest";
import type { VegaModel } from "@/bridge/types";
import { vegaModelMissingForJob } from "@/lib/nova/vegaModel";

function model(takes: VegaModel["takes"]): VegaModel {
  return {
    id: "m",
    name: "m",
    kind: "chat",
    takes,
    gives: ["text"],
    known: true,
    fits: [],
    suggested: [],
  };
}

describe("vegaModelMissingForJob", () => {
  it("says a model that sees pictures is not made for the brain job when it does not fit", () => {
    expect(vegaModelMissingForJob(model(["text", "image"]), "brain")).toBe("This model isn't made for this job.");
  });

  it("still says a text-only model cannot see pictures as the brain", () => {
    expect(vegaModelMissingForJob(model(["text"]), "brain")).toBe(
      "This model can't see pictures, so it can't see your PC.",
    );
  });

  it("says the other jobs have their own sentence", () => {
    const picture = model(["text", "image"]);
    for (const job of ["hearing", "speaking", "live"] as const) {
      expect(vegaModelMissingForJob(picture, job)).toBe("This model isn't made for this job.");
    }
  });
});
