import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { LaunchScreen } from "@/components/nova/screens/LaunchScreen";
import { assembleState, type AssembleInput } from "@/lib/nova/assemble";

const h = vi.hoisted(() => ({
  state: null as unknown as Record<string, unknown>,
  start: vi.fn(),
  stop: vi.fn(),
  connect: vi.fn(),
  enableKeepAlive: vi.fn(),
  toggleKeepAlive: vi.fn(),
  setSettings: vi.fn(),
  requestStop: vi.fn(),
  toastOk: vi.fn(),
  toastError: vi.fn(),
  toastInfo: vi.fn(),
  toastWarn: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", () => ({
  nova: {
    start: h.start,
    stop: h.stop,
    connect: h.connect,
    enableKeepAlive: h.enableKeepAlive,
    toggleKeepAlive: h.toggleKeepAlive,
    setSettings: h.setSettings,
  },
  useNova: () => h.state,
  toast: { ok: h.toastOk, error: h.toastError, info: h.toastInfo, warn: h.toastWarn },
}));
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: h.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

function makeState(over: Record<string, unknown> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Ready", keepAliveEnabled: false, reconnectOffered: true },
    plan: { planName: "Pro", isPaid: true, leftMinutes: 120 },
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
    ...over,
  };
}

let root: Root | null = null;
let container: HTMLDivElement | null = null;

async function mount(over: Record<string, unknown> = {}) {
  h.state = makeState(over);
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

async function rerender(over: Record<string, unknown> = {}) {
  h.state = makeState(over);
  await act(async () => {
    root!.render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
  });
  return container!;
}

const buttonByText = (el: HTMLElement, text: string) =>
  [...el.querySelectorAll("button")].find((b) => b.textContent?.trim() === text);

beforeEach(() => {
  h.start.mockResolvedValue(undefined);
  h.stop.mockResolvedValue(undefined);
  h.connect.mockResolvedValue(undefined);
  h.enableKeepAlive.mockResolvedValue(undefined);
  h.requestStop.mockResolvedValue(undefined);
});

afterEach(() => {
  if (root && container) act(() => root!.unmount());
  container?.remove();
  root = null;
  container = null;
  vi.clearAllMocks();
});

describe("joining a PC that is already running", () => {
  it("never starts the PC by itself when the offered PC turns off", async () => {
    const idle = { snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false } };
    await mount();

    const el = await rerender(idle);

    expect(h.start).not.toHaveBeenCalled();
    expect(el.textContent).not.toContain("Starting your PC");
  });

  it("shows the normal session page with resolution, FPS and bitrate, Connect, and the device caution", async () => {
    const el = await mount();
    const text = el.textContent ?? "";

    expect(text).toContain("Your PC is already running");
    expect(text).toContain("Connecting here may disconnect another device that is streaming it.");
    const picked = (label: string) =>
      el.querySelector(`[aria-label="${label}"] [aria-checked="true"]`)?.textContent;
    expect(picked("Resolution")).toBe("1080p");
    expect(picked("Frame rate")).toBe("60");
    expect(picked("Quality, Mbps")).toBe("20");
    expect(buttonByText(el, "Connect")).toBeTruthy();
    expect(buttonByText(el, "More settings")).toBeTruthy();
    expect(text).not.toContain("Existing session found");
    expect(text).not.toContain("Only reconnect if it's yours.");
    expect(buttonByText(el, "Reconnect")).toBeFalsy();
    expect(buttonByText(el, "Launch")).toBeFalsy();
    expect(el.querySelector(".nova-ring")).toBeTruthy();

    expect(h.connect).not.toHaveBeenCalled();
    expect(h.start).not.toHaveBeenCalled();
    expect(h.stop).not.toHaveBeenCalled();
    expect(h.requestStop).not.toHaveBeenCalled();
  });

  it("saves resolution, FPS and bitrate picked on the page without connecting", async () => {
    const el = await mount();
    const pick = (label: string, option: string) =>
      act(async () => {
        [...el.querySelectorAll<HTMLButtonElement>(`[aria-label="${label}"] button`)]
          .find((b) => b.textContent === option)!
          .click();
      });
    await pick("Resolution", "1440p");
    expect(h.setSettings).toHaveBeenLastCalledWith({ resolution: "P1440", preset: "Custom" });
    await pick("Frame rate", "120");
    expect(h.setSettings).toHaveBeenLastCalledWith({ fps: 120, preset: "Custom" });
    await pick("Quality, Mbps", "50");
    expect(h.setSettings).toHaveBeenLastCalledWith({ bitrateKbps: 50_000, preset: "Custom" });
    expect(h.connect).not.toHaveBeenCalled();
  });

  it("keeps an unusual saved bitrate visible", async () => {
    const el = await mount({ settings: { ...makeState().settings, bitrateKbps: 24_500 } });
    expect(el.querySelector('[aria-label="Quality, Mbps"] [aria-checked="true"]')?.textContent).toBe("24.5");
  });

  it("offers the same settings recommendation panel as the Ready page", async () => {
    const el = await mount({ settings: { ...makeState().settings, recommendProfile: true } });
    expect(el.textContent).toContain("Suggested:");
    expect(buttonByText(el, "Use these")).toBeTruthy();
    expect(buttonByText(el, "Keep mine")).toBeTruthy();
  });

  it("keeps the suggestion aside while the same Ready session keeps going", async () => {
    const ready = (onSince: string) => ({
      snapshot: { state: "Ready", keepAliveEnabled: false, reconnectOffered: true, onSince },
      settings: { ...makeState().settings, recommendProfile: true },
    });
    const el = await mount(ready("2026-12-30T10:00:00Z"));
    await act(async () => buttonByText(el, "Keep mine")!.click());
    expect(buttonByText(el, "Keep mine")).toBeUndefined();
    expect(el.textContent).not.toContain("Suggested:");

    await act(async () => root!.unmount());
    container!.remove();
    root = null;
    container = null;
    const again = await mount(ready("2026-12-30T10:00:00Z"));
    expect(again.textContent).not.toContain("Suggested:");
    expect(buttonByText(again, "Keep mine")).toBeUndefined();

    await act(async () => root!.unmount());
    container!.remove();
    root = null;
    container = null;
    const next = await mount(ready("2026-12-30T11:00:00Z"));
    expect(next.textContent).toContain("Suggested:");
    expect(buttonByText(next, "Keep mine")).toBeTruthy();
  });

  it("invokes connect with current settings once and blocks double submits", async () => {
    let resolveConnect!: () => void;
    h.connect.mockReturnValue(
      new Promise<void>((resolve) => {
        resolveConnect = resolve;
      }),
    );
    const el = await mount();
    const settings = h.state.settings;
    const button = buttonByText(el, "Connect") as HTMLButtonElement;

    await act(async () => {
      button.click();
      button.click();
    });
    expect(h.connect).toHaveBeenCalledTimes(1);
    expect(h.connect).toHaveBeenCalledWith(settings);
    const busy = el.querySelector('button[aria-busy="true"]') as HTMLButtonElement | null;
    expect(busy?.disabled).toBe(true);
    expect(busy?.textContent).toContain("Connecting");
    expect(h.start).not.toHaveBeenCalled();
    expect(h.stop).not.toHaveBeenCalled();
    expect(h.requestStop).not.toHaveBeenCalled();

    await act(async () => {
      resolveConnect();
      await Promise.resolve();
    });
    expect(buttonByText(el, "Connect")?.disabled).toBe(false);
  });

  it("handles connect errors visibly and allows a retry", async () => {
    h.connect.mockRejectedValueOnce(new Error("host busy")).mockResolvedValueOnce(undefined);
    const el = await mount();
    const button = buttonByText(el, "Connect") as HTMLButtonElement;

    await act(async () => {
      button.click();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(h.toastError).toHaveBeenCalledTimes(1);
    expect(el.querySelector('[role="alert"]')?.textContent).toContain("Couldn't connect");
    expect(buttonByText(el, "Connect")?.disabled).toBe(false);

    await act(async () => {
      buttonByText(el, "Connect")!.click();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(h.connect).toHaveBeenCalledTimes(2);
  });

  it("maps reconnectOffered only for Ready snapshots", () => {
    const base = {
      mode: "host",
      demo: false,
      hydrated: true,
      phase: "Ready",
      error: null,
      keepAlive: false,
      vmIp: "10.0.0.2",
      queuePosition: null,
      queueEtaSec: null,
      readySecLeft: 30,
      cooldownSecLeft: null,
      connectStage: null,
      recording: null,
      maintenanceMessage: null,
      maintenanceStartTime: null,
      maintenanceShowOnApp: null,
      windowsTest: null,
      serverTime: null,
      bootStep: 0,
      sessionSec: 0,
      idleSec: 0,
      heldSec: 0,
      stream: null,
      latencyHistory: [],
      bitrateHistory: [],
      settings: {},
      recent: [],
      archive: [],
      earlier: { count: 0, minutes: 0 },
      usedBase: 0,
      totalMinutes: 120,
      plan: {
        accountName: null,
        accountLastName: null,
        accountEmail: null,
        accountLocation: null,
        emailVerified: true,
        accountInactive: false,
        vmId: 1,
        planName: "Pro",
        subscriptionStatus: "active",
        renewDate: null,
        totalMinutes: 120,
        usedMinutes: 0,
        leftMinutes: 120,
        daysLeft: 30,
        isNightPlan: false,
        isBasic: false,
        isPaid: true,
      },
      pacePerDay: 2,
      resetAt: new Date(0),
      now: new Date(0),
      scenario: "mid",
      flags: { fastClock: false, nightPlan: false, maintenance: "none", updateAvailable: false, queueNextBoot: false },
      machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
      client: { version: "1.0.0", latestVersion: "1.0.0", path: "", hash: "", updating: false, updateProgress: null },
      caps: { h264: true, hevc: true, av1: true, hdr: true, yuv444: false, maxFps: 120, maxWidth: 2560 },
      capsKnown: true,
      launcherVersion: "1.0.0",
      timeLeftOverride: null,
      updatedAt: "2026-01-01T00:00:00Z",
      logs: [],
      diagLogs: [],
    } as unknown as AssembleInput;

    expect(assembleState({ ...base, phase: "Ready", reconnectOffered: true }).snapshot.reconnectOffered).toBe(true);
    expect(assembleState({ ...base, phase: "Ready" }).snapshot.reconnectOffered).toBe(false);
    expect(assembleState({ ...base, phase: "Connecting", reconnectOffered: true }).snapshot.reconnectOffered).toBeUndefined();

    // Why a stream ended only matters while the PC is held after it.
    expect(assembleState({ ...base, phase: "KeepAlive", streamFailure: "lost" }).snapshot.streamFailure).toBe("lost");
    expect(assembleState({ ...base, phase: "Streaming", streamFailure: "lost" }).snapshot.streamFailure).toBeNull();
  });

  it("keeps the demo countdown while removing the fake host countdown and shutdown claim", async () => {
    const offerOff = { state: "Ready", keepAliveEnabled: false, reconnectOffered: false };
    const el = await mount({ snapshot: offerOff, demo: false });
    const hostText = el.textContent ?? "";
    expect(hostText).toContain("Your PC is ready");
    expect(buttonByText(el, "Connect")).toBeTruthy();
    expect(buttonByText(el, "Stop PC")).toBeTruthy();
    expect(hostText).not.toContain("seconds left");
    expect(hostText).not.toContain("VM shuts down to save your minutes");
    expect(el.querySelector(".ready-count")).toBeNull();
    expect(hostText).not.toContain("Your PC is already running");

    await rerender({ snapshot: offerOff, demo: true, readySecLeft: 25 });
    expect(el.textContent).toContain("seconds left");
    expect(el.querySelector(".ready-count")).toBeTruthy();
  });
});