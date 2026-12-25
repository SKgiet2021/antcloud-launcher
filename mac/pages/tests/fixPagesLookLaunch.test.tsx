import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation } from "react-router-dom";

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

function makeState(over: Record<string, unknown> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Idle", keepAliveEnabled: false },
    plan: { planName: "Pro", isPaid: true, leftMinutes: 120, totalMinutes: 2400, usedMinutes: 2388 },
    remaining: 120,
    resetAt: new Date("2026-12-24T12:00:00Z"),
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
    ...over,
  };
}

function Where() {
  const loc = useLocation();
  return <span id="where">{`${loc.pathname}${loc.search}`}</span>;
}

async function render(over: Record<string, unknown> = {}) {
  // Somebody clicked Start; without that the page starts nothing.
  goStart(() => {});
  h.state = makeState(over);
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter initialEntries={["/launch"]}>
        <Where />
        <LaunchScreen />
      </MemoryRouter>,
    );
    await new Promise((resolve) => setTimeout(resolve, 30));
  });
  return container;
}

const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

beforeEach(() => {
  h.start.mockReset().mockResolvedValue(undefined);
  h.requestStop.mockReset().mockResolvedValue(undefined);
});

afterEach(() => {
  if (root && container) act(() => root!.unmount());
  container?.remove();
  root = null;
  container = null;
  vi.useRealTimers();
});

describe("launch maintenance and blockers", () => {
  it("starts even when Antcloud reports full maintenance", async () => {
    const el = await render({
      flags: { nightPlan: false, maintenance: "full" },
    });
    expect(h.start).toHaveBeenCalledTimes(1);
    expect(el.textContent).toContain("Antcloud says India is in maintenance, so this may not work.");
  });

  it("says the PC cannot start yet with no plan time, shows the reset date and opens Account", async () => {
    const el = await render({
      plan: { planName: "Pro", isPaid: true, leftMinutes: 0, totalMinutes: 2400, usedMinutes: 2400 },
      remaining: 0,
    });
    const text = el.textContent ?? "";
    expect(text).toContain("Your PC can't start yet");
    expect(text).not.toContain("starts by itself");
    expect(text).toContain("Plan resets");
    expect(h.start).not.toHaveBeenCalled();

    const button = [...el.querySelectorAll("button")].find((b) => b.textContent?.trim() === "View plan");
    expect(button).toBeTruthy();
    await act(async () => {
      button!.click();
      await tick();
    });
    expect(document.getElementById("where")?.textContent).toBe("/settings?section=account");
  });
});
