import { afterEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MicSwitch } from "@/components/nova/MicSwitch";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";
import { HOTKEYS } from "@/lib/nova/types";
import { FakeBridge } from "./fakeBridge";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

afterEach(() => {
  act(() => root?.unmount());
  container?.remove();
  root = container = null;
  delete (window as unknown as { nova?: unknown }).nova;
});

async function open(status: unknown, page = <MicSwitch />) {
  const bridge = new FakeBridge();
  bridge.responses.set("mic.status", status);
  (window as unknown as { nova?: unknown }).nova = bridge;
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(<MemoryRouter>{page}</MemoryRouter>);
    await new Promise((r) => setTimeout(r, 30));
  });
  const toggle = () => container!.querySelector<HTMLButtonElement>('[role="switch"][aria-label="Microphone"]');
  return { bridge, toggle, text: () => container!.textContent ?? "" };
}

describe("microphone switch", () => {
  it("switches the microphone and shows what the app answers", async () => {
    const { bridge, toggle, text } = await open({ on: false, state: "off" });
    expect(toggle()?.getAttribute("aria-checked")).toBe("false");
    expect(text()).toContain("can't hear you");

    bridge.responses.set("mic.set", { on: true, state: "waiting" });
    await act(async () => toggle()!.click());
    expect(bridge.invoked("mic.set").at(-1)?.payload).toEqual({ on: true });
    expect(toggle()?.getAttribute("aria-checked")).toBe("true");
  });

  it("follows Ctrl+F2 pressed inside the stream, and says when you are heard", async () => {
    const { bridge, toggle, text } = await open({ on: false, state: "off" });
    await act(async () => bridge.emit("mic.changed", { on: true, state: "live", device: "USB mic", hearing: false }));
    expect(toggle()?.getAttribute("aria-checked")).toBe("true");
    expect(text()).toContain("On, using USB mic.");
    await act(async () => bridge.emit("mic.changed", { on: true, state: "live", device: "USB mic", hearing: true }));
    expect(text()).toContain("Sending your voice from USB mic.");
    expect(HOTKEYS.some((h) => h.keys === "Ctrl+F2")).toBe(true);
  });

  it("explains a blocked microphone and opens the right Windows page", async () => {
    const { bridge, text } = await open({ on: true, state: "error", error: "blocked" });
    expect(text()).toContain("Windows does not let apps use your microphone.");
    await act(async () => [...container!.querySelectorAll("button")].find((b) => b.textContent === "Open Windows settings")!.click());
    expect(bridge.invoked("mic.openSettings")).toHaveLength(1);
  });

  it("is in the settings page too, and hidden in a build without it", async () => {
    expect((await open({ on: true, state: "waiting" }, <StreamSettingsScreen />)).toggle()?.getAttribute("aria-checked")).toBe("true");
    act(() => root?.unmount());
    expect((await open(null)).toggle()).toBeNull();
  });
});
