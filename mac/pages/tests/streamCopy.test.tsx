import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const h = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  nova: {
    setSettings: vi.fn(async () => true),
    applyPreset: vi.fn(async () => true),
    connect: vi.fn(async () => {}),
    clearError: vi.fn(),
    stop: vi.fn(async () => {}),
    logout: vi.fn(async () => {}),
    setKeepAlive: vi.fn(),
  },
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => h.state, nova: h.nova, toast: h.toast };
});
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";
import { KeepAliveScreen } from "@/components/nova/screens/KeepAliveScreen";
import { defaultSettings } from "@/lib/nova/assemble";

let root: Root | null = null;
let container: HTMLDivElement | null = null;
const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");

function makeState(over: Record<string, any> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: {
      state: "KeepAlive",
      vmIp: "10.0.0.5",
      timeLeftMinutes: 900,
      error: null,
      keepAliveEnabled: true,
      reconnectOffered: false,
      leavePrompt: false,
      holdAtRisk: false,
      updatedAt: new Date(2026, 11, 24, 12, 0, 0).toISOString(),
    },
    plan: {
      planName: "Pro",
      subscriptionStatus: "active",
      renewDate: "2027-01-01T00:00:00Z",
      totalMinutes: 2400,
      usedMinutes: 100,
      leftMinutes: 2300,
      daysLeft: 6,
      isNightPlan: false,
      isBasic: false,
      isPaid: true,
      accountName: "Ada",
      accountLastName: "Lovelace",
      accountEmail: "ada@example.com",
      accountLocation: "London",
      emailVerified: true,
      accountInactive: false,
      vmId: 7,
    },
    totalMinutes: 2400,
    remaining: 2300,
    reserveMinutes: 240,
    resetAt: new Date(2027, 0, 1),
    projection: { kind: "none" },
    segments: [],
    recent: [],
    archive: [],
    earlier: { count: 0, minutes: 0 },
    settings: { ...defaultSettings(), reduceMotion: false, showPerformanceOverlay: false, captureSystemKeys: "Never", leaveAction: "Keep" },
    machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
    client: { version: "1.0.0", latestVersion: "1.0.0", path: "/Applications/Antcloud", hash: "abc", updating: false, updateProgress: null },
    caps: { h264: false, hevc: false, av1: false, hdr: false, yuv444: false, maxFps: 0, maxWidth: 0 },
    capsKnown: false,
    flags: { nightPlan: false, maintenance: "none", updateAvailable: false, fastClock: false, queueNextBoot: false },
    night: { isOpen: true, nextOpen: null },
    now: new Date(2026, 11, 24, 12, 0, 0),
    idleSec: 90,
    heldSec: 90,
    sessionSec: 0,
    launcherVersion: "1.0.0",
    windowsTest: false,
    serverTime: null,
    maintenanceMessage: null,
    maintenanceStartTime: null,
    maintenanceShowOnApp: null,
    recording: null,
    ...over,
  };
}

async function render(node: ReactNode, path = "/") {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(<MemoryRouter initialEntries={[path]}>{node}</MemoryRouter>);
  });
  return container!;
}

beforeEach(() => {
  vi.clearAllMocks();
  h.state = makeState();
  Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
  Object.defineProperty(navigator, "userAgent", {
    configurable: true,
    value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)",
  });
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

describe("Mac video format copy", () => {
  it("tells the Mac owner about AV1 on the video format row", async () => {
    const view = await render(<StreamSettingsScreen />);
    expect(view.textContent).toContain("AV1 only runs well on a Mac with an M3 chip or newer.");
  });

  it("keeps the Windows video format note", async () => {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    Object.defineProperty(navigator, "userAgent", {
      configurable: true,
      value: "Mozilla/5.0 (Windows NT 10.0; Win64; x64)",
    });
    const view = await render(<StreamSettingsScreen />);
    expect(view.textContent).not.toContain("M3 chip");
    expect(view.textContent).toContain("Auto picks the best one both PCs can use.");
  });

  it("lists HEVC and H.264 in Help on the Mac when the host sends no formats", async () => {
    const view = await render(<SettingsScreen />, "/settings?section=help");
    const text = view.textContent ?? "";
    expect(text).toContain("Video formats this Mac can play");
    expect(text).toContain("HEVC, H.264");
    expect(text).not.toContain("Not known yet");
    expect(h.state.caps).toEqual({
      h264: false,
      hevc: false,
      av1: false,
      hdr: false,
      yuv444: false,
      maxFps: 0,
      maxWidth: 0,
    });
  });

  it("still says Not known yet on Windows when the host sends no formats", async () => {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    Object.defineProperty(navigator, "userAgent", {
      configurable: true,
      value: "Mozilla/5.0 (Windows NT 10.0; Win64; x64)",
    });
    const view = await render(<SettingsScreen />, "/settings?section=help");
    const text = view.textContent ?? "";
    expect(text).toContain("Not known yet");
    expect(text).not.toContain("HEVC, H.264");
  });
});

describe("kept-on PC data copy", () => {
  it("says a small hold uses hardly any data", async () => {
    h.state = makeState({ snapshot: { ...makeState().snapshot, holdIsSmall: true } });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("It uses plan time, but hardly any data.");
    expect(view.textContent).not.toContain("as much data as a visible stream");
  });

  it("does not speak of a hidden stream when nobody has opened one", async () => {
    h.state = makeState({ snapshot: { ...makeState().snapshot, holdHasNoStream: true } });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("Your PC is on");
    expect(view.textContent).toContain("It uses plan time, but hardly any data.");
    expect(view.textContent).toContain("since it was ready");
    expect(view.textContent).not.toMatch(/hidden|away/);
  });

  it("keeps the full data warning when holdIsSmall is missing or false", async () => {
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("It uses plan time and as much data as a visible stream.");
    expect(view.textContent).not.toContain("hardly any data");
  });

  it("updates the Settings leave note when the hold is small", async () => {
    h.state = makeState({ snapshot: { ...makeState().snapshot, holdIsSmall: true } });
    const view = await render(<SettingsScreen />);
    expect(view.textContent).toContain("It uses plan time, but hardly any data.");
    expect(view.textContent).not.toContain("as much data as streaming");
  });
});
