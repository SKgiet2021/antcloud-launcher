import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods, type NovaBridge } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

const toastMocks = vi.hoisted(() => ({ error: vi.fn() }));
vi.mock("@/lib/nova/useNova", () => ({ toast: toastMocks }));

function flush(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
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

  async reject(method: string, index: number, reason: unknown): Promise<void> {
    this.call(method, index).reject(reason);
    await flush();
  }

  async resolve(method: string, index: number): Promise<void> {
    this.call(method, index).resolve({ ok: true });
    await flush();
  }
}

function snapshot(state: string, keepAliveEnabled: boolean, updatedAt: string) {
  return {
    state,
    vmIp: "10.0.0.5",
    queuePosition: null,
    timeLeftMinutes: 90,
    error: null,
    keepAliveEnabled,
    updatedAt,
  };
}

function expectSafeToast(secret: string): void {
  expect(toastMocks.error).toHaveBeenCalledWith(expect.any(String), expect.any(String));
  expect(JSON.stringify(toastMocks.error.mock.calls)).not.toContain(secret);
}

let controllers: HostSessionController[] = [];

function makeController(bridge: NovaBridge): HostSessionController {
  const controller = new HostSessionController(bridge);
  controllers.push(controller);
  return controller;
}

beforeEach(() => {
  toastMocks.error.mockReset();
});

afterEach(() => {
  controllers.forEach((controller) => controller.dispose());
  controllers = [];
});

describe("host optimistic feedback", () => {
  it("rolls back failed stream settings and toasts without raw host details", async () => {
    const secret = "upstream-secret-token";
    const bridge = new FakeBridge();
    bridge.failures.set(BridgeMethods.settingsSet, new Error(secret));
    const controller = makeController(bridge);
    await flush();

    controller.setSettings({ fps: 144, hdr: true });
    expect(controller.state.settings.fps).toBe(144);
    expect(controller.state.settings.hdr).toBe(true);

    await flush();
    expect(controller.state.settings.fps).toBe(60);
    expect(controller.state.settings.hdr).toBe(false);
    expectSafeToast(secret);
  });

  it("rolls back only unchanged fields when a stale settings request rejects", async () => {
    const bridge = new DeferredBridge();
    const controller = makeController(bridge);
    await flush();
    bridge.defer(BridgeMethods.settingsSet);

    controller.setSettings({ fps: 144, bitrateKbps: 30000 });
    controller.setSettings({ bitrateKbps: 40000 });
    expect(controller.state.settings.bitrateKbps).toBe(40000);

    await bridge.reject(BridgeMethods.settingsSet, 0, new Error("old edit failed"));
    expect(controller.state.settings.fps).toBe(60);
    expect(controller.state.settings.bitrateKbps).toBe(40000);

    await bridge.resolve(BridgeMethods.settingsSet, 1);
    expect(controller.state.settings.bitrateKbps).toBe(40000);
  });

  it("does not roll back a setting confirmed by a newer host event", async () => {
    const bridge = new DeferredBridge();
    const controller = makeController(bridge);
    await flush();
    bridge.defer(BridgeMethods.settingsSet);

    controller.setSettings({ fps: 144 });
    bridge.emit(BridgeEvents.settingsChanged, { fps: 120 });
    expect(controller.state.settings.fps).toBe(120);

    await bridge.reject(BridgeMethods.settingsSet, 0, new Error("late failure"));
    expect(controller.state.settings.fps).toBe(120);
  });

  it("keeps Keep Alive intent separate from active presence and rolls back rejection", async () => {
    const secret = "bridge-keepalive-secret";
    const bridge = new FakeBridge();
    bridge.failures.set(BridgeMethods.keepAliveSet, new Error(secret));
    const controller = makeController(bridge);
    await flush();
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("KeepAlive", false, "2025-01-01T10:00:00.000Z"));
    expect(controller.state.snapshot.state).toBe("KeepAlive");
    expect(controller.state.snapshot.keepAliveEnabled).toBe(false);

    controller.setKeepAlive(true);
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);
    expect(controller.state.snapshot.state).toBe("KeepAlive");

    await flush();
    expect(controller.state.snapshot.keepAliveEnabled).toBe(false);
    expect(controller.state.snapshot.state).toBe("KeepAlive");
    expectSafeToast(secret);
  });

  it("rolls back a rejected Keep Alive toggle", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set(BridgeMethods.keepAliveToggle, new Error("toggle rejected"));
    const controller = makeController(bridge);
    await flush();
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", false, "2025-01-01T10:00:00.000Z"));

    controller.toggleKeepAlive();
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);
    expect(controller.state.snapshot.state).toBe("Streaming");

    await flush();
    expect(controller.state.snapshot.keepAliveEnabled).toBe(false);
    expect(controller.state.snapshot.state).toBe("Streaming");
    expectSafeToast("toggle rejected");
  });

  it("ignores stale Keep Alive rejection after rapid newer edits", async () => {
    const bridge = new DeferredBridge();
    const controller = makeController(bridge);
    await flush();
    bridge.defer(BridgeMethods.keepAliveSet);

    controller.setKeepAlive(true);
    controller.setKeepAlive(false);
    controller.setKeepAlive(true);
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);

    await bridge.reject(BridgeMethods.keepAliveSet, 0, new Error("first failed"));
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);

    await bridge.resolve(BridgeMethods.keepAliveSet, 1);
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);
    await bridge.resolve(BridgeMethods.keepAliveSet, 2);
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);
  });

  it("lets a newer host snapshot reconcile Keep Alive before a stale rejection", async () => {
    const bridge = new DeferredBridge();
    const controller = makeController(bridge);
    await flush();
    bridge.defer(BridgeMethods.keepAliveSet);
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", false, "2025-01-01T10:00:00.000Z"));

    controller.setKeepAlive(true);
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", false, "2025-01-01T10:00:01.000Z"));
    expect(controller.state.snapshot.keepAliveEnabled).toBe(false);

    await bridge.reject(BridgeMethods.keepAliveSet, 0, new Error("late rejection"));
    expect(controller.state.snapshot.keepAliveEnabled).toBe(false);
    expect(controller.state.snapshot.state).toBe("Streaming");
  });
});