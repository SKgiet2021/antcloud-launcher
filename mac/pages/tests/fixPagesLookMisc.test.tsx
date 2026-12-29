import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { FakeBridge } from "./fakeBridge";

const h = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
  nova: {
    start: vi.fn(),
    connect: vi.fn(),
    enableKeepAlive: vi.fn(),
    setSettings: vi.fn(),
    setFlag: vi.fn(),
    runSpeedTest: vi.fn(),
    lastSpeedTest: vi.fn(),
    cancelSpeedTest: vi.fn(),
  },
  requestStop: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => h.state, nova: h.nova, toast: h.toast };
});
vi.mock("@/lib/nova/sessionActions", () => ({
  requestStop: h.requestStop,
  dismissErrorToIdle: vi.fn().mockResolvedValue(undefined),
  startAgainPending: () => false,
  takeStartAgain: () => false,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { DashboardScreen } from "@/components/nova/screens/DashboardScreen";
import { GameShelf } from "@/components/nova/GameShelf";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";
import { SpeedtestScreen } from "@/components/nova/screens/SpeedtestScreen";
import { endedLabel } from "@/lib/nova/format";

let root: Root | null = null;
let container: HTMLDivElement | null = null;
const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

const settings = {
  preflight: true,
  recommendProfile: false,
  preset: "Balanced",
  resolution: "P1080",
  aspectRatio: "R16x9",
  fps: 60,
  bitrateKbps: 20000,
  codec: "Auto",
  decoder: "Auto",
  hdr: false,
  yuv444: false,
  vsync: true,
  framePacing: false,
  autoFallback: false,
  packetSize: 0,
  audio: "Stereo",
  audioOnHost: false,
  absoluteMouse: false,
  captureSystemKeys: "Never",
  commandShortcuts: true,
  mouseButtonsSwap: false,
  touchscreenTrackpad: false,
  backgroundGamepad: false,
  multiController: false,
  gameOptimizations: false,
  reverseScrollDirection: false,
  swapGamepadButtons: false,
  nightMode: false,
  keepAwake: false,
  quitAfter: false,
  muteOnFocusLoss: false,
  showPerformanceOverlay: false,
  autoPair: false,
  leaveAction: "Ask",
  reduceMotion: false,
  recordFps: 60,
  recordBitrateKbps: 20000,
  recordHardware: true,
  recordMic: false,
  recordSystemAudio: true,
  screenshotFormat: "Png",
  instantReplay: false,
  instantReplaySeconds: 60,
  customWidth: 1920,
  customHeight: 1080,
  clipboardSync: false,
};

function makeState(over: Record<string, any> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false },
    plan: { planName: "Pro", isPaid: true, leftMinutes: 120, totalMinutes: 2400, usedMinutes: 2280 },
    totalMinutes: 2400,
    remaining: 120,
    reserveMinutes: 240,
    resetAt: new Date("2026-12-24T12:00:00Z"),
    projection: { kind: "none" },
    segments: [],
    recent: [],
    archive: [],
    earlier: { count: 0, minutes: 0 },
    settings,
    machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
    client: { version: "1.0.0" },
    caps: { h264: true, hevc: true, av1: true, hdr: false, yuv444: false, maxFps: 120, maxWidth: 2560 },
    capsKnown: true,
    flags: { nightPlan: false, maintenance: "none" },
    night: { isOpen: true, nextOpen: null },
    now: new Date(2026, 11, 24, 12, 0, 0),
    recording: null,
    vmIp: "10.0.0.2",
    readySecLeft: 30,
    cooldownSecLeft: null,
    connectStage: 0,
    bootStep: 4,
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
  h.state = makeState();
  h.nova.lastSpeedTest.mockResolvedValue(null);
  h.nova.runSpeedTest.mockResolvedValue(null);
  h.nova.setSettings.mockResolvedValue(true);
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  document.body.innerHTML = "";
  delete (window as unknown as { nova?: unknown }).nova;
});

describe("panic shortcut without a PC", () => {
  it("does not arm or promise to stop anything while the PC is off", async () => {
    h.state = makeState({ snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false } });
    await render(<GlobalLayer />);
    await act(async () => {
      window.dispatchEvent(
        new KeyboardEvent("keydown", {
          key: "x",
          ctrlKey: true,
          shiftKey: true,
          bubbles: true,
          cancelable: true,
        }),
      );
      await tick();
    });
    expect(h.toast.warn).not.toHaveBeenCalled();
  });
});

describe("no plan time left on Home", () => {
  it("shows the reset date instead of saying it runs out today, and the shelf says no plan time left", async () => {
    const bridge = new FakeBridge();
    (window as unknown as { nova?: unknown }).nova = bridge;
    bridge.responses.set("games.list", {
      helper: "ready",
      games: [{ id: "steam:1", name: "Game 1", source: "steam", shown: true }],
      pending: null,
    });
    h.state = makeState({
      plan: { planName: "Pro", isPaid: true, leftMinutes: 0, totalMinutes: 2400, usedMinutes: 2400 },
      remaining: 0,
      projection: { kind: "short", zeroAt: new Date(2026, 11, 24, 12, 0, 0), pace: 100 },
    });
    await render(<DashboardScreen />);
    const text = container!.textContent ?? "";
    expect(text).toContain("Plan resets");
    expect(text).not.toContain("runs out on");

    if (root) act(() => root!.unmount());
    container?.remove();
    await render(<GameShelf />);
    expect(container!.textContent).toContain("No plan time left");
  });
});

describe("disabled switches", () => {
  it("makes the HDR switch really disabled when the cloud PC lacks it", async () => {
    h.state = makeState({ capsKnown: true, caps: { ...makeState().caps, hdr: false } });
    await render(<StreamSettingsScreen />);
    const hdr = container!.querySelector<HTMLButtonElement>('button[aria-label="High dynamic range"]');
    expect(hdr?.disabled).toBe(true);
  });
});

describe("speed test states and words", () => {
  it("refuses to start while the PC is kept on and hides the stays-off sentence", async () => {
    h.state = makeState({ snapshot: { state: "KeepAlive", keepAliveEnabled: true, reconnectOffered: false } });
    await render(<SpeedtestScreen />);
    expect(container!.textContent).not.toContain("stays off");
    const start = [...container!.querySelectorAll("button")].find(
      (b) => b.textContent?.trim() === "Start test",
    );
    await act(async () => {
      start!.click();
      await tick();
    });
    expect(h.nova.runSpeedTest).not.toHaveBeenCalled();
    expect(container!.textContent).toContain("Not started. Close the stream first");
  });

  it("says upload also carries the microphone", async () => {
    h.nova.lastSpeedTest.mockResolvedValue({
      latencyMs: 30,
      jitterMs: 2,
      lossPercent: 0,
      downloadMbps: 100,
      uploadMbps: 12,
      suggested: { bitrateKbps: 20000, resolution: "1080", fps: 60, thinUpload: false, downloadHeadroomKbps: 80000 },
      verdict: "good",
      completedAt: new Date().toISOString(),
    });
    await render(<SpeedtestScreen />);
    expect(container!.textContent).toContain("mouse, keyboard and microphone");
  });

  it("calls held time Kept on in history labels", () => {
    expect(endedLabel({ ended: "kept", held: 25 })).toBe("Kept on 25m");
  });
});
