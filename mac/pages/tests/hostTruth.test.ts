import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import {
  BridgeEvents,
  BridgeMethods,
  type HostSnapshotWire,
  type PlanWire,
  type SessionRecordWire,
  type StreamStatusWire,
} from "@/bridge/types";
import { fmtDate } from "@/lib/nova/format";
import { STOP_NOT_CONNECTED, STOP_NOT_SENT } from "@/lib/nova/failureText";
import { MockSessionController } from "@/lib/nova/mockController";
import type { SessionState } from "@/lib/nova/types";
import { FakeBridge } from "./fakeBridge";

/* ————————————————————————————————————————————————————————————————————————————
   Host truth: every controller answer must come from what the host actually
   says — confirmed actions, honest history, phase-driven progress and errors
   that never turn "could not check" into "up to date".
   ———————————————————————————————————————————————————————————————————————————— */

const toastMocks = vi.hoisted(() => ({ error: vi.fn() }));
vi.mock("@/lib/nova/useNova", () => ({ toast: toastMocks }));

function flush(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

function iso(sec: number): string {
  return new Date(Date.UTC(2025, 0, 1, 10, 0, sec)).toISOString();
}

function snapshot(
  state: SessionState,
  updatedAt: string,
  extra: Partial<HostSnapshotWire> = {},
): HostSnapshotWire {
  return {
    state,
    vmIp: "10.0.0.5",
    queuePosition: null,
    timeLeftMinutes: 90,
    error: null,
    keepAliveEnabled: state === "KeepAlive",
    updatedAt,
    ...extra,
  };
}

function plan(overrides: Partial<PlanWire> = {}): PlanWire {
  return {
    planName: "Supultimate",
    subscriptionStatus: "active",
    renewDate: "2025-02-01T00:00:00Z",
    totalMinutes: 2400,
    usedMinutes: 350,
    leftMinutes: 2050,
    daysLeft: 6,
    isNightPlan: false,
    isBasic: false,
    isPaid: true,
    ...overrides,
  };
}

function streamStatus(latencyMs: number, bitrateKbps: number): StreamStatusWire {
  return {
    incomingFps: 59,
    decodingFps: 60,
    latencyMs,
    latencyVarianceMs: 2,
    bitrateKbps,
    audioChannels: 2,
    videoWidth: 1920,
    videoHeight: 1080,
    videoFps: 60,
    firstVideoPacket: true,
    connectionStatus: 4,
  };
}

interface DeferredCall {
  payload?: unknown;
  resolve: (value: unknown) => void;
  reject: (reason?: unknown) => void;
}

class DeferredBridge extends FakeBridge {
  private queued = new Map<string, DeferredCall[]>();

  defer(method: string): void {
    this.queued.set(method, []);
  }

  override invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    const queue = this.queued.get(method);
    if (!queue) return super.invoke<T>(method, payload);
    this.invokes.push({ method, payload });
    return new Promise<T>((resolve, reject) => {
      queue.push({ payload, resolve: resolve as (value: unknown) => void, reject });
    });
  }

  call(method: string, index = 0): DeferredCall {
    const call = this.queued.get(method)?.[index];
    if (!call) throw new Error(`Missing deferred ${method} call ${index}`);
    return call;
  }

  async resolve(method: string, index = 0, value: unknown = { ok: true }): Promise<void> {
    this.call(method, index).resolve(value);
    await flush();
  }

  async reject(method: string, index: number, reason: unknown): Promise<void> {
    this.call(method, index).reject(reason);
    await flush();
  }
}

let controllers: HostSessionController[] = [];
let mocks: MockSessionController[] = [];
let bridges: MockHostBridge[] = [];

async function make(bridge: FakeBridge = new FakeBridge()) {
  const controller = new HostSessionController(bridge);
  controllers.push(controller);
  await flush();
  return { bridge, controller };
}

function makeMock(): MockSessionController {
  const mock = new MockSessionController();
  mocks.push(mock);
  return mock;
}

beforeEach(() => {
  toastMocks.error.mockReset();
});

afterEach(() => {
  controllers.forEach((controller) => controller.dispose());
  controllers = [];
  mocks.forEach((mock) => mock.dispose());
  mocks = [];
  bridges.forEach((bridge) => bridge.dispose());
  bridges = [];
  vi.useRealTimers();
});

describe("night plan hours", () => {
  it("uses the server offset and advances from the moment the clock arrived", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 11, 30, 19, 30));
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);
    controllers.push(controller);
    bridge.emit(BridgeEvents.planChanged, plan({ isNightPlan: true }));
    expect(controller.state.night.isOpen).toBe(true);
    const clock = (serverTime: string) => bridge.emit(BridgeEvents.environmentChanged, { serverTime });
    clock("2026-12-31T00:29:59.0000000+05:30");
    expect(controller.state.night.isOpen).toBe(false);
    vi.advanceTimersByTime(1000);
    expect(controller.state.night.isOpen).toBe(true);
    clock("2026-12-31T09:34:59-04:00");
    expect(controller.state.night.isOpen).toBe(true);
    vi.advanceTimersByTime(1000);
    expect(controller.state.night.isOpen).toBe(false);
    clock("no answer");
    expect(controller.state.night.isOpen).toBe(true);
  });
});

describe("1. controller actions", () => {
  it("explains an unsent stop and still accepts a local cancellation", async () => {
    const { bridge, controller } = await make();
    bridge.responses.set(BridgeMethods.sessionStop, { sent: false, cancelled: false });

    // A reconnect offer: the PC runs, but this Mac was never connected to it.
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", iso(1), { reconnectOffered: true }));
    await expect(controller.stop()).rejects.toThrow(STOP_NOT_CONNECTED);
    expect(controller.state.snapshot.state).toBe("Ready");
    expect(controller.state.snapshot.reconnectOffered).toBe(true);

    // Connected before, but the connection to the server was gone at Stop.
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", iso(2), { reconnectOffered: false }));
    await expect(controller.stop()).rejects.toThrow(STOP_NOT_SENT);

    bridge.responses.set(BridgeMethods.sessionStop, { sent: false, cancelled: true });
    await expect(controller.stop()).resolves.toBeUndefined();
  });

  it("resolveLeave sends { keep } and reports host confirmation", async () => {
    const { bridge, controller } = await make();

    await expect(controller.resolveLeave(true)).resolves.toBe(true);
    expect(bridge.lastPayload(BridgeMethods.sessionResolveLeave)).toEqual({ keep: true });

    bridge.responses.set(BridgeMethods.sessionResolveLeave, { ok: false });
    await expect(controller.resolveLeave(true)).resolves.toBe(false);

    bridge.responses.delete(BridgeMethods.sessionResolveLeave);
    bridge.failures.set(BridgeMethods.sessionResolveLeave, new Error("host unavailable"));
    await expect(controller.resolveLeave(false)).resolves.toBe(false);
    expect(bridge.lastPayload(BridgeMethods.sessionResolveLeave)).toEqual({ keep: false });
  });

  it("hideStream asks the host to hide only while Streaming", async () => {
    const { bridge, controller } = await make();

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Idle", iso(1)));
    await expect(controller.hideStream()).resolves.toBe(false);
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", iso(2)));
    await expect(controller.hideStream()).resolves.toBe(false);
    expect(bridge.invoked(BridgeMethods.sessionHideStream)).toHaveLength(0);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", iso(3)));
    await expect(controller.hideStream()).resolves.toBe(true);
    expect(bridge.invoked(BridgeMethods.sessionHideStream)).toHaveLength(1);
    expect(bridge.invoked(BridgeMethods.sessionHideStream)[0].payload).toBeUndefined();

    bridge.responses.set(BridgeMethods.sessionHideStream, { ok: false });
    await expect(controller.hideStream()).resolves.toBe(false);

    bridge.responses.delete(BridgeMethods.sessionHideStream);
    bridge.failures.set(BridgeMethods.sessionHideStream, new Error("toggle refused"));
    await expect(controller.hideStream()).resolves.toBe(false);
  });

  it("takeScreenshot sends the requested format and surfaces host errors", async () => {
    const { bridge, controller } = await make();

    bridge.responses.set(BridgeMethods.recordingScreenshot, {
      ok: true,
      path: "C:\\shots\\frame.jpg",
    });
    await expect(controller.takeScreenshot("JPEG")).resolves.toBe("C:\\shots\\frame.jpg");
    expect(bridge.lastPayload(BridgeMethods.recordingScreenshot)).toEqual({ format: "JPEG" });

    bridge.responses.set(BridgeMethods.recordingScreenshot, {
      ok: false,
      error: "The streaming window is not open.",
    });
    await expect(controller.takeScreenshot("PNG")).rejects.toThrow(
      "The streaming window is not open.",
    );
    expect(bridge.lastPayload(BridgeMethods.recordingScreenshot)).toEqual({ format: "PNG" });
  });

  it("setSettings resolves true only after host confirmation and false after rollback", async () => {
    const bridge = new DeferredBridge();
    const { controller } = await make(bridge);
    bridge.defer(BridgeMethods.settingsSet);

    const confirmed = controller.setSettings({ fps: 144 });
    expect(controller.state.settings.fps).toBe(144);
    await bridge.resolve(BridgeMethods.settingsSet, 0);
    await expect(confirmed).resolves.toBe(true);
    expect(controller.state.settings.fps).toBe(144);

    const rejected = controller.setSettings({ hdr: true });
    expect(controller.state.settings.hdr).toBe(true);
    await bridge.reject(BridgeMethods.settingsSet, 1, new Error("host refused"));
    await expect(rejected).resolves.toBe(false);
    expect(controller.state.settings.hdr).toBe(false);
    expect(controller.state.settings.fps).toBe(144);
    expect(toastMocks.error).toHaveBeenCalledTimes(1);
  });

  it("setSettings treats an explicit host refusal as a failed save", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.settingsSet, { ok: false });
    const { controller } = await make(bridge);

    await expect(controller.setSettings({ fps: 120 })).resolves.toBe(false);
    expect(controller.state.settings.fps).toBe(60);
    expect(toastMocks.error).toHaveBeenCalledTimes(1);
  });

  it("a failed patch superseded by a newer patch of the same key rolls back silently", async () => {
    const bridge = new DeferredBridge();
    const { controller } = await make(bridge);
    bridge.defer(BridgeMethods.settingsSet);

    const stale = controller.setSettings({ fps: 144 });
    const newer = controller.setSettings({ fps: 120 });
    await bridge.reject(BridgeMethods.settingsSet, 0, new Error("old edit failed"));
    await expect(stale).resolves.toBe(false);
    expect(controller.state.settings.fps).toBe(120);
    expect(toastMocks.error).not.toHaveBeenCalled();

    await bridge.resolve(BridgeMethods.settingsSet, 1);
    await expect(newer).resolves.toBe(true);
    expect(controller.state.settings.fps).toBe(120);
    expect(toastMocks.error).not.toHaveBeenCalled();
  });

  it("one failed multi-key patch produces a single error toast", async () => {
    const bridge = new DeferredBridge();
    const { controller } = await make(bridge);
    bridge.defer(BridgeMethods.settingsSet);

    const pending = controller.setSettings({ fps: 90, hdr: true });
    await bridge.reject(BridgeMethods.settingsSet, 0, new Error("save failed"));
    await expect(pending).resolves.toBe(false);
    expect(controller.state.settings.fps).toBe(60);
    expect(controller.state.settings.hdr).toBe(false);
    expect(toastMocks.error).toHaveBeenCalledTimes(1);
  });

  it("mock controller implements hideStream, resolveLeave, screenshot and settings", async () => {
    const mock = makeMock();

    mock.setState("Ready");
    await expect(mock.hideStream()).resolves.toBe(false);

    mock.setState("Streaming");
    await expect(mock.hideStream()).resolves.toBe(true);
    expect(mock.state.snapshot.state).toBe("KeepAlive");
    expect(mock.state.snapshot.keepAliveEnabled).toBe(true);
    expect(mock.state.snapshot.leavePrompt).toBe(true);
    expect(mock.state.snapshot.holdAtRisk).toBe(true);

    await expect(mock.resolveLeave(true)).resolves.toBe(true);
    expect(mock.state.snapshot.state).toBe("KeepAlive");
    expect(mock.state.snapshot.leavePrompt).toBe(false);
    expect(mock.state.snapshot.holdAtRisk).toBe(false);

    await expect(mock.setSettings({ fps: 90 })).resolves.toBe(true);
    expect(mock.state.settings.fps).toBe(90);
    await expect(mock.takeScreenshot("JPEG")).resolves.toBeNull();

    await expect(mock.resolveLeave(false)).resolves.toBe(true);
    expect(mock.state.snapshot.state).toBe("Cooldown");
    expect(mock.state.snapshot.keepAliveEnabled).toBe(false);
    expect(mock.state.snapshot.leavePrompt).toBeUndefined();
    await expect(mock.resolveLeave(true)).resolves.toBe(false);
    await expect(mock.hideStream()).resolves.toBe(false);
  });

  it("mock bridge routes the new actions to the mock controller", async () => {
    const mock = makeMock();
    const bridge = new MockHostBridge(mock);
    bridges.push(bridge);

    mock.setState("Streaming");
    await bridge.invoke(BridgeMethods.keepAliveToggle);
    expect(mock.state.snapshot.state).toBe("KeepAlive");
    expect(mock.state.snapshot.leavePrompt).toBe(true);
    expect(mock.state.snapshot.holdAtRisk).toBe(true);

    await expect(bridge.invoke<boolean>(BridgeMethods.sessionResolveLeave, { keep: true })).resolves.toBe(true);
    expect(mock.state.snapshot.leavePrompt).toBe(false);
    expect(mock.state.snapshot.holdAtRisk).toBe(false);

    mock.setState("Streaming");
    await expect(bridge.invoke<boolean>(BridgeMethods.sessionResolveLeave, { keep: true })).resolves.toBe(false);

    const shot = vi.spyOn(mock, "takeScreenshot");
    await expect(
      bridge.invoke<{ ok: boolean; path: string | null }>(BridgeMethods.recordingScreenshot, {
        format: "JPEG",
      }),
    ).resolves.toEqual({ ok: true, path: null });
    expect(shot).toHaveBeenCalledWith("JPEG");

    await expect(bridge.invoke<boolean>(BridgeMethods.settingsSet, { fps: 120 })).resolves.toBe(true);
    expect(mock.state.settings.fps).toBe(120);

    mock.setState("KeepAlive");
    await expect(bridge.invoke<boolean>(BridgeMethods.sessionResolveLeave, { keep: false })).resolves.toBe(true);
    expect(mock.state.snapshot.state).toBe("Cooldown");
  });
});

describe("2. leavePrompt and holdAtRisk", () => {
  it("passes leavePrompt only in KeepAlive and holdAtRisk through any phase", async () => {
    const { bridge, controller } = await make();

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Streaming", iso(1), { leavePrompt: true, holdAtRisk: true }),
    );
    expect(controller.state.snapshot.leavePrompt).toBeUndefined();
    expect(controller.state.snapshot.holdAtRisk).toBe(true);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Ready", iso(2), { leavePrompt: true, holdAtRisk: false }),
    );
    expect(controller.state.snapshot.leavePrompt).toBeUndefined();
    expect(controller.state.snapshot.holdAtRisk).toBe(false);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("KeepAlive", iso(3), { leavePrompt: true, holdAtRisk: true }),
    );
    expect(controller.state.snapshot.leavePrompt).toBe(true);
    expect(controller.state.snapshot.holdAtRisk).toBe(true);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("KeepAlive", iso(4), { leavePrompt: false, holdAtRisk: false }),
    );
    expect(controller.state.snapshot.leavePrompt).toBe(false);
    expect(controller.state.snapshot.holdAtRisk).toBe(false);
  });

  it("defaults both flags to false when the host omits them", async () => {
    const { bridge, controller } = await make();
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("KeepAlive", iso(1)));
    expect(controller.state.snapshot.leavePrompt).toBe(false);
    expect(controller.state.snapshot.holdAtRisk).toBe(false);
  });
});

describe("3. latency and bitrate history", () => {
  it("clears history when a stream reconnects or a new session starts", async () => {
    const { bridge, controller } = await make();

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", iso(1)));
    bridge.emit(BridgeEvents.streamStatusChanged, streamStatus(18, 24_800));
    expect(controller.state.latencyHistory).toEqual([18]);
    expect(controller.state.bitrateHistory).toEqual([25]);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", iso(2)));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", iso(3)));
    expect(controller.state.latencyHistory).toEqual([]);
    expect(controller.state.bitrateHistory).toEqual([]);

    bridge.emit(BridgeEvents.streamStatusChanged, streamStatus(22, 20_000));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Connecting", iso(4)));
    expect(controller.state.latencyHistory).toEqual([]);
    expect(controller.state.bitrateHistory).toEqual([]);

    bridge.emit(BridgeEvents.streamStatusChanged, streamStatus(31, 30_000));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Starting", iso(5)));
    expect(controller.state.latencyHistory).toEqual([]);
    expect(controller.state.bitrateHistory).toEqual([]);
  });

  it("clears history synchronously when the UI starts or connects", async () => {
    const { bridge, controller } = await make();
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", iso(1)));
    bridge.emit(BridgeEvents.streamStatusChanged, streamStatus(18, 24_800));

    await controller.connect(controller.state.settings);
    expect(controller.state.latencyHistory).toEqual([]);
    expect(controller.state.bitrateHistory).toEqual([]);

    bridge.emit(BridgeEvents.streamStatusChanged, streamStatus(25, 21_000));
    await controller.start({ settings: controller.state.settings, keepAlive: false });
    expect(controller.state.latencyHistory).toEqual([]);
    expect(controller.state.bitrateHistory).toEqual([]);
  });
});

describe("4. full host history", () => {
  it("keeps all 50 host records across recent and archive", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    const records: SessionRecordWire[] = Array.from({ length: 50 }, (_, i) => ({
      id: `r${i}`,
      start: new Date(Date.UTC(2025, 0, 1, 9, 0, i)).toISOString(),
      minutes: 10 + i,
      held: 0,
      ended: "you" as const,
      kind: "stream" as const,
    }));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Idle", iso(1)));
    bridge.emit(
      BridgeEvents.planChanged,
      plan({ usedMinutes: 1900, leftMinutes: 500 }),
    );
    bridge.emit(BridgeEvents.historyChanged, records);

    expect(controller.state.recent).toHaveLength(5);
    expect(controller.state.archive).toHaveLength(45);
    const ids = new Set(
      [...controller.state.recent, ...controller.state.archive].map((record) => record.id),
    );
    expect(ids.size).toBe(50);
    expect(controller.state.recent.map((record) => record.id)).toEqual([
      "r0",
      "r1",
      "r2",
      "r3",
      "r4",
    ]);
    expect(controller.state.archive.map((record) => record.id)).toContain("r49");
    expect(controller.state.earlier.minutes).toBe(175);
  });
});

describe("5. boot progress from host states", () => {
  it("maps Starting, Booting, Connecting and Ready to proven steps without a timer", async () => {
    const { bridge, controller } = await make();
    vi.useFakeTimers();
    try {
      bridge.emit(BridgeEvents.snapshotChanged, snapshot("Starting", iso(1)));
      expect(controller.state.bootStep).toBe(0);

      bridge.emit(BridgeEvents.snapshotChanged, snapshot("Booting", iso(2)));
      expect(controller.state.bootStep).toBe(2);

      vi.advanceTimersByTime(6_000);
      bridge.emit(BridgeEvents.snapshotChanged, snapshot("Booting", iso(2)));
      expect(controller.state.bootStep).toBe(2);

      bridge.emit(BridgeEvents.snapshotChanged, snapshot("Connecting", iso(3)));
      expect(controller.state.bootStep).toBe(3);

      bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", iso(4)));
      expect(controller.state.bootStep).toBe(4);

      bridge.emit(BridgeEvents.snapshotChanged, snapshot("Idle", iso(5)));
      expect(controller.state.bootStep).toBe(0);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("6. cooldown derived from snapshot updatedAt", () => {
  it("resumes the remaining cooldown after a UI reconnect instead of restarting at 90 s", async () => {
    const updatedAt = new Date(Date.now() - 30_000).toISOString();
    const { bridge, controller } = await make();

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Cooldown", updatedAt));
    expect(controller.state.snapshot.state).toBe("Cooldown");
    const left = controller.state.cooldownSecLeft;
    expect(left).not.toBeNull();
    expect(left ?? 0).toBeGreaterThan(55);
    expect(left ?? 0).toBeLessThanOrEqual(60.5);

    const second = new FakeBridge();
    const reconnected = await make(second);
    second.emit(BridgeEvents.snapshotChanged, snapshot("Cooldown", updatedAt));
    const resumed = reconnected.controller.state.cooldownSecLeft;
    expect(resumed).not.toBeNull();
    expect(resumed ?? 0).toBeGreaterThan(55);
    expect(resumed ?? 0).toBeLessThanOrEqual(60.5);
  });

  it("uses now when the snapshot has no updatedAt and drops cooldown outside the phase", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);

    const missing = snapshot("Cooldown", iso(1));
    delete missing.updatedAt;
    bridge.emit(BridgeEvents.snapshotChanged, missing);
    const fallback = controller.state.cooldownSecLeft;
    expect(fallback).not.toBeNull();
    expect(fallback ?? 0).toBeGreaterThan(88);
    expect(fallback ?? 0).toBeLessThanOrEqual(90.5);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Idle", iso(2)));
    expect(controller.state.cooldownSecLeft).toBeNull();

    const fresh = new FakeBridge();
    const current = await make(fresh);
    fresh.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Cooldown", new Date(Date.now()).toISOString()),
    );
    const fromNow = current.controller.state.cooldownSecLeft;
    expect(fromNow ?? 0).toBeGreaterThan(88);
    expect(fromNow ?? 0).toBeLessThanOrEqual(90.5);
  });
});

describe("7. unknown renew date", () => {
  it("exposes a missing renewDate as null, never the 9999 sentinel", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Idle", iso(1)));
    bridge.emit(
      BridgeEvents.planChanged,
      plan({ renewDate: null, usedMinutes: 154, leftMinutes: 2246 }),
    );
    bridge.emit(BridgeEvents.historyChanged, [
      {
        id: "s1",
        start: new Date(Date.now() - 2 * 86_400_000).toISOString(),
        minutes: 108,
        held: 0,
        ended: "you",
        kind: "stream",
      },
      {
        id: "s2",
        start: new Date(Date.now() - 86_400_000).toISOString(),
        minutes: 46,
        held: 0,
        ended: "idle",
        kind: "stream",
      },
    ]);

    expect(controller.state.plan?.renewDate).toBeNull();
    expect(controller.state.resetAt).toBeNull();
    expect(controller.state.projection).toEqual({ kind: "none" });
    expect(fmtDate(controller.state.resetAt)).toBe("Unknown");
  });

  it("keeps a real renewDate and treats an unparseable one as unknown", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Idle", iso(1)));
    bridge.emit(BridgeEvents.planChanged, plan({ renewDate: "2025-02-01T00:00:00Z" }));
    expect(controller.state.resetAt).toBeInstanceOf(Date);
    expect(controller.state.resetAt?.toISOString()).toBe("2025-02-01T00:00:00.000Z");
    expect(fmtDate(controller.state.resetAt)).not.toBe("Unknown");

    bridge.emit(BridgeEvents.planChanged, plan({ renewDate: "not-a-date" }));
    expect(controller.state.resetAt).toBeNull();
    expect(fmtDate(null)).toBe("Unknown");
  });
});

describe("8. update check errors", () => {
  it("keeps the host's error when the check itself fails", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set(BridgeMethods.updateCheck, new Error("update service unreachable"));
    const { controller } = await make(bridge);
    await expect(controller.checkUpdate()).resolves.toEqual({
      available: false,
      error: "update service unreachable",
    });
  });

  it("passes a host-reported error through checkUpdate instead of calling it up to date", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.updateCheck, { available: false, error: "offline" });
    const { controller } = await make(bridge);
    await expect(controller.checkUpdate()).resolves.toEqual({ available: false, error: "offline" });
  });

  it("does not overwrite update state when the host reports an error", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    bridge.emit(BridgeEvents.environmentChanged, {
      machine: { name: "fra-1", region: "Frankfurt", rttMs: 14, ip: "10.0.0.5", spec: "8 vcpu" },
      client: { version: "1.4.2", path: "C:\\nova.exe", hash: "AA" },
      latestVersion: "1.5.0",
    });
    expect(controller.state.client.latestVersion).toBe("1.5.0");

    bridge.responses.set(BridgeMethods.updateCheck, { available: false, error: "offline" });
    controller.runUpdate();
    await flush();
    expect(controller.state.client.latestVersion).toBe("1.5.0");
    expect(controller.state.client.updating).toBe(false);
    expect(controller.state.client.updateProgress).toBeNull();
  });

  it("rejects a malformed update result rather than trusting it", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.updateCheck, { available: false, error: 42 });
    const { controller } = await make(bridge);
    await expect(controller.checkUpdate()).resolves.toBeNull();
  });
});
