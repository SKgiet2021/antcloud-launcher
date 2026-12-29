import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import { defaultSettings } from "@/lib/nova/assemble";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: { setSettings: vi.fn(async () => true) },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { shortcut } from "@/lib/nova/platform";
import { HOTKEYS } from "@/lib/nova/types";

let root: Root | null = null;
let container: HTMLDivElement | null = null;
let baseState: NovaState;
const original = Object.getOwnPropertyDescriptor(navigator, "platform");

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  vi.clearAllMocks();
  mocks.nova.setSettings.mockResolvedValue(true);
  Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
  mocks.state = {
    ...baseState,
    demo: false,
    hydrated: true,
    plan: null,
    remaining: 100,
    recording: null,
    snapshot: { ...baseState.snapshot, state: "Idle", reconnectOffered: false },
    settings: { ...defaultSettings(), reduceMotion: false },
    machine: { name: "", region: "", rttMs: 0, ip: "", spec: "" },
    client: { version: "1.0.0", hash: "abc" },
    flags: { ...baseState.flags, updateAvailable: false },
    now: new Date("2026-12-26T12:00:00Z"),
  };
});

afterEach(async () => {
  if (root) {
    await act(async () => root!.unmount());
  }
  root = null;
  container?.remove();
  container = null;
  document.body.innerHTML = "";
  if (original) Object.defineProperty(navigator, "platform", original);
  else Reflect.deleteProperty(navigator, "platform");
});

async function renderSettings() {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter initialEntries={["/settings?section=capture"]}>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await new Promise((resolve) => setTimeout(resolve, 20));
  });
}

const buttonInGroup = (label: string, text: string) =>
  [...(document.querySelector(`[role="radiogroup"][aria-label="${label}"]`)?.querySelectorAll("button") ?? [])].find(
    (button) => button.textContent?.trim() === text,
  ) as HTMLButtonElement | undefined;

describe("instant replay settings", () => {
  it("is off by default and keeps nothing until switched on", async () => {
    await renderSettings();
    const toggle = document.querySelector<HTMLButtonElement>('[role="switch"][aria-label="Instant replay"]');
    expect(toggle).toBeTruthy();
    expect(toggle!.getAttribute("aria-checked")).toBe("false");
    expect(document.body.textContent).toContain("Off keeps nothing.");
    expect(document.querySelector('[role="radiogroup"][aria-label="Instant replay length"]')).toBeNull();

    await act(async () => {
      toggle!.click();
      await new Promise((resolve) => setTimeout(resolve, 20));
    });
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ instantReplay: true });
  });

  it("offers 30 seconds, 1 minute and 2 minutes and saves the chosen length", async () => {
    mocks.state.settings = { ...mocks.state.settings, instantReplay: true, instantReplaySeconds: 60 };
    await renderSettings();

    const group = document.querySelector('[role="radiogroup"][aria-label="Instant replay length"]');
    expect(group).toBeTruthy();
    expect([...group!.querySelectorAll("button")].map((b) => b.textContent?.trim())).toEqual([
      "30 seconds",
      "1 minute",
      "2 minutes",
    ]);
    expect(buttonInGroup("Instant replay length", "1 minute")!.getAttribute("aria-checked")).toBe("true");
    expect(document.body.textContent).toContain("Press ⌃⌥⇧R in the stream.");
    expect(document.body.textContent).toContain("up to 1 GB");

    await act(async () => {
      buttonInGroup("Instant replay length", "30 seconds")!.click();
      await new Promise((resolve) => setTimeout(resolve, 20));
    });
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ instantReplaySeconds: 30 });

    await act(async () => {
      buttonInGroup("Instant replay length", "2 minutes")!.click();
      await new Promise((resolve) => setTimeout(resolve, 20));
    });
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ instantReplaySeconds: 120 });
  });

  it("lists the replay shortcut with the Mac symbols", () => {
    const entry = HOTKEYS.find((hotkey) => hotkey.keys === "Ctrl+Alt+Shift+R");
    expect(entry?.label).toBe("Save an instant replay");
    expect(shortcut("Ctrl+Alt+Shift+R", true)).toBe("⌃⌥⇧R");
    expect(shortcut("Ctrl+Alt+Shift+R", false)).toBe("Ctrl+Alt+Shift+R");
  });
});
