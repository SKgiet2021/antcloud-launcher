import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { LaunchScreen } from "@/components/nova/screens/LaunchScreen";
import { goStart } from "@/lib/nova/sessionActions";

const h = vi.hoisted(() => ({
  state: null as unknown as Record<string, unknown>,
  start: vi.fn(),
  stop: vi.fn(),
  applyPreset: vi.fn(),
  connect: vi.fn(),
  enableKeepAlive: vi.fn(),
  toggleKeepAlive: vi.fn(),
  setKeepAlive: vi.fn(),
  requestStop: vi.fn(),
  toastOk: vi.fn(),
  toastError: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", () => ({
  nova: {
    start: h.start,
    stop: h.stop,
    applyPreset: h.applyPreset,
    connect: h.connect,
    enableKeepAlive: h.enableKeepAlive,
    toggleKeepAlive: h.toggleKeepAlive,
    setKeepAlive: h.setKeepAlive,
  },
  useNova: () => h.state,
  toast: { ok: h.toastOk, error: h.toastError, info: vi.fn(), warn: vi.fn() },
}));

vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: h.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

const settings = (over: Record<string, unknown> = {}) => ({
  preflight: true,
  recommendProfile: false,
  preset: "Balanced",
  resolution: "1080P",
  fps: 60,
  codec: "H264",
  ...over,
});

function makeState(over: Record<string, unknown> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Idle", keepAliveEnabled: false },
    plan: { planName: "Pro", isPaid: true, leftMinutes: 120 },
    settings: settings(),
    machine: { name: "Host A", region: "India", rttMs: 0, ip: "10.0.0.2", spec: "8 vCPU" },
    client: { version: "Unknown" },
    caps: { h264: false, hevc: false, av1: false, hdr: false, yuv444: false, maxFps: 0, maxWidth: 0 },
    capsKnown: false,
    flags: { nightPlan: false, maintenance: "none" },
    night: { isOpen: true, nextOpen: null },
    vmIp: null,
    readySecLeft: 60,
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

const readyOverrides = {
  snapshot: { state: "Ready", keepAliveEnabled: false },
  settings: settings({ recommendProfile: true }),
  machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
  capsKnown: true,
  caps: { h264: true, hevc: true, av1: true, hdr: true, yuv444: false, maxFps: 120, maxWidth: 2560 },
};

let root: Root | null = null;
let container: HTMLDivElement | null = null;

async function render(overrides: Record<string, unknown> = {}) {
  // Somebody clicked Start; without that the page starts nothing.
  goStart(() => {});
  h.state = makeState(overrides);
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
  return container;
}

async function rerender(overrides: Record<string, unknown> = {}) {
  h.state = makeState(overrides);
  await act(async () => {
    root!.render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
  });
}

const buttonByText = (el: HTMLElement, text: string) =>
  [...el.querySelectorAll("button")].find((b) => b.textContent?.trim() === text);

beforeEach(() => {
  h.start.mockResolvedValue(undefined);
  h.stop.mockResolvedValue(undefined);
  h.applyPreset.mockResolvedValue(true);
  h.connect.mockResolvedValue(undefined);
  h.enableKeepAlive.mockResolvedValue(undefined);
  h.requestStop.mockResolvedValue(undefined);
});

afterEach(() => {
  if (root && container) act(() => root!.unmount());
  container?.remove();
  root = null;
  container = null;
  vi.useRealTimers();
  vi.clearAllMocks();
});

describe("launch flow", () => {
  it("cancels a start still waiting for sign-in", async () => {
    h.start.mockReturnValueOnce(new Promise(() => {}));
    const el = await render();
    await act(async () => buttonByText(el, "Cancel")!.click());
    expect(h.stop).toHaveBeenCalledTimes(1);
  });

  it("does not stop anything before starting", async () => {
    const el = await render({ remaining: 0 });
    await act(async () => buttonByText(el, "Cancel")!.click());
    expect(h.start).not.toHaveBeenCalled();
    expect(h.stop).not.toHaveBeenCalled();
  });

  it("host preflight lists only checks it can really do and starts exactly once", async () => {
    const el = await render();
    const text = el.textContent ?? "";
    // What the app could not check is left out: no made-up result and no empty row.
    const checks = [...el.querySelectorAll(".lp-check")].map((row) => row.textContent ?? "");
    expect(checks).toHaveLength(1);
    expect(checks[0]).toContain("Plan time");
    expect(text).not.toContain("GB free");
    expect(text).not.toContain("HEVC");
    expect(text).not.toContain("connected");
    expect(text).toContain("All good, starting now.");
    expect(h.start).toHaveBeenCalledTimes(1);

    await rerender();
    expect(h.start).toHaveBeenCalledTimes(1);
  });

  it("keeps real blockers and never auto-starts while blocked", async () => {
    const el = await render({
      plan: { planName: "Pro", isPaid: true, leftMinutes: 0 },
      flags: { nightPlan: true, maintenance: "full" },
      night: { isOpen: false, nextOpen: "00:30" },
    });
    const text = el.textContent ?? "";
    expect(h.start).not.toHaveBeenCalled();
    expect(text).toContain("no time left");
    expect(text).toContain("India is in maintenance");
    expect(text).toContain("Night plans start at 00:30");
    expect(text).not.toContain("All good");
  });

  it("skips preflight checks when preflight is disabled in settings", async () => {
    const el = await render({ settings: settings({ preflight: false }) });
    expect(el.querySelector(".lp-checks")).toBeNull();
    expect(el.textContent).toContain("The check before starting is turned off.");
    expect(h.start).toHaveBeenCalledTimes(1);
  });

  it("awaits applyPreset, blocks double-clicks, and shows host rejection visibly", async () => {
    let resolveApply!: (v: boolean) => void;
    h.applyPreset.mockReturnValue(
      new Promise<boolean>((resolve) => {
        resolveApply = resolve;
      }),
    );
    const el = await render(readyOverrides);
    const button = buttonByText(el, "Use these");
    expect(button).toBeTruthy();

    await act(async () => {
      button!.click();
      button!.click();
    });
    expect(h.applyPreset).toHaveBeenCalledTimes(1);
    expect(h.applyPreset).toHaveBeenCalledWith("LowLatency");
    expect(h.toastOk).not.toHaveBeenCalled();

    await act(async () => {
      resolveApply(false);
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(h.toastOk).not.toHaveBeenCalled();
    expect(h.toastError).toHaveBeenCalledTimes(1);
    const text = el.textContent ?? "";
    expect(text).toContain("Couldn't apply Low latency");
    expect(text).not.toContain("Using the suggested settings");
    const again = buttonByText(el, "Use these");
    expect(again?.disabled).toBe(false);
  });

  it("suggests nothing without a measured delay or over the user's own settings", async () => {
    const el = await render({
      ...readyOverrides,
      machine: { name: "Host A", region: "India", rttMs: 0, ip: "10.0.0.2", spec: "8 vCPU" },
    });
    expect(buttonByText(el, "Use these")).toBeUndefined();
    expect(buttonByText(el, "Connect")).toBeTruthy();

    await rerender({ ...readyOverrides, settings: { ...settings({ recommendProfile: true }), preset: "Custom" } });
    expect(buttonByText(el, "Use these")).toBeUndefined();
  });

  it("confirms preset success only after host accepts and routes manual stop via requestStop", async () => {
    h.applyPreset.mockResolvedValue(true);
    const el = await render(readyOverrides);
    const applyButton = buttonByText(el, "Use these");
    await act(async () => {
      applyButton!.click();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(h.applyPreset).toHaveBeenCalledWith("LowLatency");
    expect(h.toastOk).toHaveBeenCalledTimes(1);
    // The host answers with the settings it now uses.
    await rerender({ ...readyOverrides, settings: { ...settings({ recommendProfile: true }), preset: "LowLatency" } });
    expect(el.textContent).toContain("Using the suggested settings");

    const shutDown = buttonByText(el, "Stop PC");
    await act(async () => {
      shutDown!.click();
    });
    expect(h.requestStop).toHaveBeenCalledTimes(1);
    expect(h.stop).not.toHaveBeenCalled();
  });

  it("stops saying the suggestion is on once the user picks something else", async () => {
    const el = await render(readyOverrides);
    await act(async () => buttonByText(el, "Use these")!.click());
    await rerender({ ...readyOverrides, settings: { ...settings({ recommendProfile: true }), preset: "Custom" } });
    expect(el.textContent).not.toContain("Using the suggested settings");
  });

  it("connects once on a double click", async () => {
    h.connect.mockReturnValue(new Promise(() => {}));
    const el = await render(readyOverrides);
    const button = buttonByText(el, "Connect")!;
    await act(async () => {
      button.click();
      button.click();
    });
    expect(h.connect).toHaveBeenCalledTimes(1);
  });

  it("demo preflight still simulates with timers and starts once", async () => {
    vi.useFakeTimers();
    const el = await render({
      demo: true,
      client: { version: "0.16.1" },
      machine: { name: "Host A", region: "India", rttMs: 18, ip: "10.0.0.2", spec: "8 vCPU" },
    });
    expect(h.start).not.toHaveBeenCalled();
    await act(async () => {
      await vi.advanceTimersByTimeAsync(4000);
    });
    expect(h.start).toHaveBeenCalledTimes(1);
    expect(el.textContent).toContain("All good, starting now.");
  });

  it("explains a start that waits for the last session, and lets it be called off", async () => {
    const el = await render({
      snapshot: { state: "Starting", keepAliveEnabled: false },
      cooldownSecLeft: 42.4,
    });
    expect(el.textContent).toContain("Closing your last session first");
    expect(el.textContent).toContain("43seconds at most");
    expect(el.textContent).toContain("your PC starts by itself");
    await act(async () => buttonByText(el, "Cancel")!.click());
    expect(h.requestStop).toHaveBeenCalledTimes(1);

    await rerender({ snapshot: { state: "Starting", keepAliveEnabled: false }, cooldownSecLeft: 0 });
    expect(el.textContent).toContain("Almost done");
  });

  it("uses singular words when one second is left to wait", async () => {
    await render({
      snapshot: { state: "Starting", keepAliveEnabled: false },
      cooldownSecLeft: 1,
    });
    expect(document.body.textContent).toContain("1second at most");

    await rerender({
      snapshot: { state: "Starting", keepAliveEnabled: false },
      queuePosition: -1,
      queueAttempt: 0,
      queueNextAttemptAt: new Date(Date.now() + 1000).toISOString(),
    });
    expect(document.body.textContent).toContain("1second to the next check");

    await rerender({ ...readyOverrides, demo: true, readySecLeft: 1 });
    expect(document.body.textContent).toContain("1second left");
  });

  it("does not ask for a second look while the host is looking for a free PC", async () => {
    const waiting = {
      snapshot: { state: "Starting", keepAliveEnabled: false },
      queuePosition: -1,
      queueAttempt: 3,
    };
    const el = await render({ ...waiting, queueNextAttemptAt: new Date(Date.now() + 20_000).toISOString() });
    expect(buttonByText(el, "Check now")!.disabled).toBe(false);
    await rerender({ ...waiting, queueNextAttemptAt: null });
    expect(el.textContent).toContain("Checking now");
    expect(buttonByText(el, "Check now")!.disabled).toBe(true);
  });
});
