import { afterEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const state = {
  demo: false,
  mode: "host",
  hydrated: true,
  snapshot: { state: "Ready", keepAliveEnabled: false, reconnectOffered: true },
  plan: { planName: "Pro", isPaid: true, leftMinutes: 120 },
  remaining: 120,
  settings: {
    preflight: true,
    recommendProfile: false,
    preset: "Balanced",
    resolution: "P1080",
    fps: 60,
    bitrateKbps: 20000,
    codec: "Auto",
    leaveAction: "Ask",
  },
  machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
  client: { version: "1.0.0" },
  caps: { h264: true, hevc: true, av1: true, hdr: true, yuv444: false, maxFps: 120, maxWidth: 2560 },
  capsKnown: true,
  flags: { nightPlan: false, maintenance: "none" },
  night: { isOpen: true, nextOpen: null },
  vmIp: "10.0.0.2",
  readySecLeft: 30,
  connectStage: 0,
  bootStep: 0,
  queuePosition: null,
  queueAttempt: null,
  queueNextAttemptAt: null,
  queueLastResult: null,
  launcherVersion: "1.0.0",
};

const mocks = vi.hoisted(() => ({
  enableKeepAlive: vi.fn(),
  start: vi.fn(),
  stop: vi.fn(),
  connect: vi.fn(),
  requestStop: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", () => ({
  nova: {
    start: mocks.start,
    stop: mocks.stop,
    connect: mocks.connect,
    enableKeepAlive: mocks.enableKeepAlive,
  },
  useNova: () => state,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
}));
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: mocks.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { LaunchScreen } from "@/components/nova/screens/LaunchScreen";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

afterEach(() => {
  if (root && container) act(() => root!.unmount());
  container?.remove();
  root = null;
  container = null;
  vi.clearAllMocks();
});

describe("keeping a reconnect offer on", () => {
  it("offers to keep a PC on that was found running", async () => {
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    await act(async () => {
      root!.render(
        <MemoryRouter>
          <LaunchScreen />
        </MemoryRouter>,
      );
    });
    expect(container.textContent).toContain("Your PC is already running");
    expect(
      [...container.querySelectorAll("button")].some(
        (b) => b.textContent?.trim() === "Keep PC on without opening the stream",
      ),
    ).toBe(true);
  });
});
