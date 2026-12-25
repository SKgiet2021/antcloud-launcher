import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const h = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
  nova: {
    setSettings: vi.fn(),
    setFlag: vi.fn(),
    connect: vi.fn(),
    startRecording: vi.fn(async () => {}),
    stopRecording: vi.fn(async () => {}),
    pauseRecording: vi.fn(async () => {}),
    resumeRecording: vi.fn(async () => {}),
    takeScreenshot: vi.fn(async () => "/tmp/shot.png"),
    exportDiagnostics: vi.fn(),
    openPlans: vi.fn(),
    openSupport: vi.fn(),
  },
  requestStop: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => h.state, nova: h.nova, toast: h.toast };
});
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: h.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { Recorder } from "@/components/nova/Recorder";
import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { defaultSettings } from "@/lib/nova/assemble";

let root: Root | null = null;
let container: HTMLDivElement | null = null;
const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");

function makeState(over: Record<string, any> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false },
    plan: { planName: "Pro", isPaid: true, leftMinutes: 120, totalMinutes: 2400, usedMinutes: 100 },
    totalMinutes: 2400,
    remaining: 120,
    reserveMinutes: 240,
    resetAt: new Date("2026-12-24T12:00:00Z"),
    projection: { kind: "none" },
    segments: [],
    recent: [],
    archive: [],
    earlier: { count: 0, minutes: 0 },
    settings: { ...defaultSettings(), reduceMotion: false, showPerformanceOverlay: false, captureSystemKeys: "Never" },
    machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
    client: { version: "1.0.0", path: "/Applications/Antcloud", hash: "abc", updating: false, updateProgress: null },
    caps: { h264: true, hevc: true, av1: true, hdr: false, yuv444: false, maxFps: 120, maxWidth: 2560 },
    capsKnown: true,
    flags: { nightPlan: false, maintenance: "none" },
    night: { isOpen: true, nextOpen: null },
    now: new Date(2026, 11, 24, 12, 0, 0),
    recording: null,
    windowsTest: false,
    serverTime: null,
    maintenanceMessage: null,
    maintenanceStartTime: null,
    vmIp: null,
    readySecLeft: 30,
    cooldownSecLeft: null,
    connectStage: 0,
    bootStep: 0,
    queuePosition: null,
    queueAttempt: null,
    queueNextAttemptAt: null,
    queueLastResult: null,
    sessionSec: 0,
    heldSec: 0,
    launcherVersion: "1.0.0",
    ...over,
  };
}

async function render(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(<MemoryRouter>{node}</MemoryRouter>);
    await tick();
  });
  return container;
}

beforeEach(() => {
  vi.clearAllMocks();
  h.state = makeState();
  Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
  Object.defineProperty(navigator, "userAgent", {
    configurable: true,
    value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)",
  });
  window.matchMedia = vi.fn().mockReturnValue({
    matches: false,
    media: "",
    onchange: null,
    addListener: () => {},
    removeListener: () => {},
    addEventListener: () => {},
    removeEventListener: () => {},
    dispatchEvent: () => false,
  }) as unknown as typeof window.matchMedia;
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  document.body.innerHTML = "";
  if (originalPlatform) Object.defineProperty(navigator, "platform", originalPlatform);
  else Reflect.deleteProperty(navigator, "platform");
  if (originalUserAgent) Object.defineProperty(navigator, "userAgent", originalUserAgent);
  else Reflect.deleteProperty(navigator, "userAgent");
});

describe("Mac shortcuts and wording", () => {
  it("shows Command-slash and the menu shortcuts in the list", async () => {
    await render(<GlobalLayer />);
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent("keydown", { key: "F1", bubbles: true, cancelable: true }));
      await tick();
    });
    const dialog = document.querySelector('[role="dialog"]');
    expect(dialog).toBeTruthy();
    const text = dialog?.textContent ?? "";
    const keys = [...(dialog?.querySelectorAll(".keycap") ?? [])].map((k) => k.textContent);
    expect(keys).toContain("⌘/");
    expect(keys).not.toContain("F1");
    for (const combo of ["⌘1", "⌘2", "⌘3", "⌘4", "⌘,", "⌘0", "⌘[", "⌘⇧V", "⌘⇧R", "⌘⇧P", "⌘⇧S"]) {
      expect(text).toContain(combo);
    }
  });

  it("ignores the F8 and F9 launcher branches on the Mac", async () => {
    h.state = makeState({ snapshot: { state: "Streaming", keepAliveEnabled: false, reconnectOffered: false } });
    await render(<GlobalLayer />);
    await act(async () => {
      window.dispatchEvent(
        new KeyboardEvent("keydown", { key: "F8", ctrlKey: true, bubbles: true, cancelable: true }),
      );
      window.dispatchEvent(new KeyboardEvent("keydown", { key: "F9", bubbles: true, cancelable: true }));
      await tick();
    });
    expect(h.nova.setSettings).not.toHaveBeenCalled();
  });

  it("says Show in Finder for a saved recording", async () => {
    h.state = makeState({
      recording: {
        state: "Idle",
        filePath: "/Users/ada/Movies/Antcloud/one.mp4",
        elapsedMs: 60_000,
        width: 1920,
        height: 1080,
        fps: 60,
        bitrateKbps: 20000,
        hardware: true,
        audio: "system",
        warning: null,
        error: null,
        processCpuPercent: 4,
        workingSetBytes: 0,
        diskFreeBytes: 1e9,
        fileBytes: 1000,
      },
    });
    await render(<Recorder />);
    expect(container!.textContent).toContain("Show in Finder");
    expect(container!.textContent).not.toContain("Show in folder");
  });

  it("hides the Windows test channel from Help on the Mac", async () => {
    await render(<SettingsScreen />);
    const help = [...container!.querySelectorAll("button")].find(
      (b) => b.textContent?.trim() === "Help and logs",
    );
    await act(async () => {
      help!.click();
      await tick();
    });
    const text = container!.textContent ?? "";
    expect(text).toContain("Help and logs");
    expect(text).not.toContain("Windows test channel");
  });
});
