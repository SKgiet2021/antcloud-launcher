import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const h = vi.hoisted(() => ({
  state: {} as Record<string, unknown>,
  start: vi.fn(),
  requestStop: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", () => ({
  nova: { start: h.start },
  useNova: () => h.state,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
}));
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: h.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { LaunchScreen } from "@/components/nova/screens/LaunchScreen";
import { goStart } from "@/lib/nova/sessionActions";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

beforeEach(() => {
  h.start.mockResolvedValue(undefined);
  h.state = {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Idle", keepAliveEnabled: false },
    plan: {
      planName: "Pro",
      isPaid: true,
      leftMinutes: 12,
      totalMinutes: 2400,
      usedMinutes: 2388,
    },
    remaining: 8,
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
    vmIp: null,
    readySecLeft: 30,
    connectStage: 0,
    bootStep: 0,
    queuePosition: null,
    queueAttempt: null,
    queueNextAttemptAt: null,
    queueLastResult: null,
    launcherVersion: "1.0.0",
  };
});

afterEach(() => {
  if (root && container) act(() => root!.unmount());
  container?.remove();
  root = null;
  container = null;
  vi.clearAllMocks();
});

describe("launch reads the live plan time", () => {
  it("shows the remaining time instead of the sign-in snapshot", async () => {
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    goStart(() => {});
    await act(async () => {
      root!.render(
        <MemoryRouter>
          <LaunchScreen />
        </MemoryRouter>,
      );
    });
    const text = container.textContent ?? "";
    expect(text).toContain("8m");
    expect(text).not.toContain("12m");
  });
});
