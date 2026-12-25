import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    connect: vi.fn(),
    setSettings: vi.fn(),
    startRecording: vi.fn(async () => {}),
    stopRecording: vi.fn(async () => {}),
    pauseRecording: vi.fn(async () => {}),
    resumeRecording: vi.fn(async () => {}),
    takeScreenshot: vi.fn(async () => "/tmp/shot.png"),
  },
}));

vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));
vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => mocks.state,
    nova: mocks.nova,
    toast: mocks.toast,
  };
});

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { Recorder } from "@/components/nova/Recorder";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";
import { defaultSettings } from "@/lib/nova/assemble";
import { DesktopAlertsSettings } from "@/components/nova/screens/DesktopAlertsSettings";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");

const key = async (init: KeyboardEventInit) => {
  await act(async () => {
    window.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ...init }));
    await new Promise((resolve) => setTimeout(resolve, 20));
  });
};

async function render(node: React.ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(<MemoryRouter>{node}</MemoryRouter>);
    await new Promise((resolve) => setTimeout(resolve, 30));
  });
}

beforeEach(() => {
  vi.clearAllMocks();
  localStorage.clear();
  Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
  Object.defineProperty(navigator, "userAgent", {
    configurable: true,
    value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)",
  });
  mocks.state = {
    demo: false,
    hydrated: true,
    plan: null,
    remaining: 100,
    recording: null,
    snapshot: { state: "Streaming", reconnectOffered: false },
    settings: { reduceMotion: false, showPerformanceOverlay: false, captureSystemKeys: "Never" },
    client: { version: "1.0.0", hash: "abc" },
    flags: {},
  };
});

afterEach(async () => {
  if (root) {
    await act(async () => root?.unmount());
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
  if (originalPlatform) Object.defineProperty(navigator, "platform", originalPlatform);
  else Reflect.deleteProperty(navigator, "platform");
  if (originalUserAgent) Object.defineProperty(navigator, "userAgent", originalUserAgent);
  else Reflect.deleteProperty(navigator, "userAgent");
});

describe("Mac rendering", () => {
  it("shows Mac wording and Mac shortcut hints", async () => {
    await render(
      <>
        <GlobalLayer />
        <DesktopAlertsSettings />
      </>,
    );

    let text = document.body.textContent ?? "";
    expect(text).toContain("Show Mac notifications");
    expect(text).toContain("Shows a sample, so you can check that macOS lets them through.");
    expect(text).not.toContain("Windows alerts");

    await key({ key: "F1" });
    text = document.body.textContent ?? "";
    expect(text).toContain("⌃⌥⇧Q");
    expect(text).toContain("⌃ fn F9");
    expect(text).toContain("⌘⇧X");
    expect(text).toContain("Paste what you copied on this Mac");
    expect(text).not.toContain("Ctrl+F9");
    expect(text).not.toContain("Ctrl+Shift+X");
  });

  it("accepts Command+Shift+R, P and S in the recorder", async () => {
    await render(<Recorder />);
    expect(container!.textContent).toContain("⌘⇧R");

    await key({ key: "R", metaKey: true, shiftKey: true });
    await key({ key: "S", metaKey: true, shiftKey: true });
    expect(mocks.nova.startRecording).toHaveBeenCalledTimes(1);
    expect(mocks.nova.takeScreenshot).toHaveBeenCalledTimes(1);
  });

  it("offers Mac shortcuts for the cloud PC, on by default", async () => {
    mocks.state.settings = { ...defaultSettings(), reduceMotion: false };
    mocks.state.machine = { name: "", region: "", rttMs: 0, ip: "", spec: "" };
    await render(<StreamSettingsScreen />);

    const toggle = container!.querySelector<HTMLElement>('[role="switch"][aria-label="Mac shortcuts on your PC"]');
    expect(toggle?.getAttribute("aria-checked")).toBe("true");
    await act(async () => toggle!.click());
    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ commandShortcuts: false });
  });
});
