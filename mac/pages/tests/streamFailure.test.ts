import { describe, expect, it } from "vitest";
import { streamFailureText } from "@/lib/nova/streamFailure";

const KINDS = ["no-video", "weak-network", "host", "encoder", "lost", "unreachable", "format"];

describe("why a stream ended", () => {
  it("has a plain sentence for every word the stream window can send", () => {
    for (const kind of KINDS) {
      for (const mac of [true, false]) {
        const text = streamFailureText(kind, mac);
        expect(text, kind).toMatch(/^[A-Z].*\.$/);
        expect(text).not.toMatch(/error|port|DRM|null|undefined/i);
      }
    }
  });

  it("says nothing for a word it does not know", () => {
    expect(streamFailureText("something-new", true)).toBeNull();
    expect(streamFailureText(null, true)).toBeNull();
    expect(streamFailureText(undefined, true)).toBeNull();
  });

  it("names the Mac on a Mac and the PC on a PC", () => {
    expect(streamFailureText("unreachable", true)).toContain("Your Mac could not reach your PC");
    expect(streamFailureText("unreachable", false)).toContain("This PC could not reach your cloud PC");
  });
});
