import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { FakeBridge } from "./fakeBridge";

let bridge: FakeBridge;
let NovaApp: ComponentType;
let goStart: typeof import("@/lib/nova/sessionActions").goStart;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

beforeAll(async () => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
  ({ goStart } = await import("@/lib/nova/sessionActions"));
});

beforeEach(() => {
  bridge.invokes = [];
});

afterEach(() => {
  if (root && container) act(() => root?.unmount());
  container?.remove();
  container = null;
  root = null;
});

const idlePlan = {
  accountName: "Ethernet",
  planName: "Supultimate",
  subscriptionStatus: "active",
  renewDate: "2025-02-01T00:00:00Z",
  totalMinutes: 2400,
  usedMinutes: 1113,
  leftMinutes: 1287,
  daysLeft: 6,
  isNightPlan: false,
  isBasic: false,
  isPaid: true,
};

function pushSnap(snapshot: Record<string, unknown>) {
  bridge.emit("session.snapshotChanged", {
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    updatedAt: new Date().toISOString(),
    ...snapshot,
  });
}

async function emitSnap(snapshot: Record<string, unknown>) {
  await act(async () => {
    pushSnap(snapshot);
    await tick();
  });
}

async function renderAt(hash: string) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    window.location.hash = hash;
    root!.render(<NovaApp />);
    await tick();
  });
  await act(async () => {
    await tick(160);
  });
}

describe("live session transitions through /launch", () => {
  it("keeps the existing stream when a host moves Ready -> Connecting -> Streaming on /launch", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Ready", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await renderAt("#/launch");
    expect(container?.textContent).toContain("Your PC is ready");

    await emitSnap({ state: "Connecting", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await act(async () => {
      bridge.emit("session.streamStatusChanged", {
        incomingFps: 118.8,
        decodingFps: 118.7,
        latencyMs: 14,
        latencyVarianceMs: 2,
        bitrateKbps: 30000,
        audioChannels: 2,
        videoWidth: 1920,
        videoHeight: 1080,
        videoFps: 120,
        firstVideoPacket: true,
        connectionStatus: 0,
      });
      bridge.emit("recording.changed", {
        state: "Recording",
        elapsedMs: 65_000,
        width: 1920,
        height: 1080,
        fps: 120,
        bitrateKbps: 25_000,
        hardware: true,
        audio: "system",
        warning: "Microphone access is blocked by Windows privacy settings — recording system audio only.",
        processCpuPercent: 12,
        workingSetBytes: 512 * 1024 * 1024,
        diskFreeBytes: 200 * 1_000_000_000,
      });
      await tick();
    });
    await emitSnap({ state: "Streaming", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });

    expect(bridge.invoked("session.start")).toEqual([]);
    expect(window.location.hash).toBe("#/streaming");
    const text = container?.textContent ?? "";
    expect(text).toContain("Recording");
    expect(text).toContain("01:05");
    expect(text).toContain("1920×1080");
    expect(text).toContain("119 fps");
  });

  it.each([
    ["Streaming", "10.0.0.5", null, "#/streaming"],
    ["KeepAlive", "10.0.0.5", null, "#/keepalive"],
    ["Cooldown", null, null, "#/cooldown"],
    ["Error", null, "vmissue", "#/errors/vmissue"],
    ["LoggedOut", null, null, "#/login"],
  ] as const)("redirects a deep-linked /launch while %s without starting", async (state, vmIp, error, expectedHash) => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state, vmIp, error, timeLeftMinutes: vmIp ? 900 : null, keepAliveEnabled: state === "KeepAlive" });
    await renderAt("#/launch");

    expect(bridge.invoked("session.start")).toEqual([]);
    expect(window.location.hash).toBe(expectedHash);
  });

  it("ignores mock deep-link params in host mode", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Ready", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    const hash = "#/launch?state=streaming&screen=settings&error=vmissue&offline=1";
    await renderAt(hash);

    expect(window.location.hash).toBe(hash);
    expect(container?.textContent).toContain("Your PC is ready");
    expect(bridge.invoked("session.start")).toEqual([]);
  });
  it("starts nothing when the start page is reloaded or opened without a click on Start", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    await renderAt("#/launch");

    expect(bridge.invoked("session.start")).toEqual([]);
    expect(window.location.hash).toBe("#/");
  });

  it("starts nothing when the user goes back to the start page of a PC that went off", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Ready", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await renderAt("#/launch");
    await act(async () => {
      window.location.hash = "#/stream-settings";
      await tick(60);
    });
    await emitSnap({ state: "Idle" });
    expect(window.location.hash).toBe("#/stream-settings");

    await act(async () => {
      window.history.back();
      await tick(160);
    });

    expect(bridge.invoked("session.start")).toEqual([]);
    expect(window.location.hash).toBe("#/");
  });

  it("still starts exactly once when Idle preflight transitions into a live session", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    goStart(() => {});
    await renderAt("#/launch");
    expect(bridge.invoked("session.start")).toHaveLength(1);

    await emitSnap({ state: "Starting" });
    await emitSnap({ state: "Booting" });
    await emitSnap({ state: "Ready", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await emitSnap({ state: "Connecting", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await emitSnap({ state: "Streaming", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });

    expect(bridge.invoked("session.start")).toHaveLength(1);
    expect(window.location.hash).toBe("#/streaming");
  });
});
