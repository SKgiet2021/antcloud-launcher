import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

/** A host that answers session.start only when the test says so. */
class SlowStartBridge extends FakeBridge {
  private answers: Array<() => void> = [];
  answer = () => {
    this.answers.shift()?.();
  };
  override async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    if (method === BridgeMethods.sessionStart) {
      this.invokes.push({ method, payload });
      await new Promise<void>((resolve) => this.answers.push(resolve));
      return { ok: true } as T;
    }
    return super.invoke<T>(method, payload);
  }
}

let bridge: SlowStartBridge;
let controller: HostSessionController;

const snap = (state: string) =>
  bridge.emit(BridgeEvents.snapshotChanged, {
    state,
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    updatedAt: new Date().toISOString(),
  });
const start = () => controller.start({ settings: controller.state.settings, keepAlive: false });
const shown = () => controller.state.snapshot.state;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-24T10:00:00Z"));
  bridge = new SlowStartBridge();
  controller = new HostSessionController(bridge);
  controller.subscribe(() => {});
});
afterEach(() => {
  controller.dispose();
  vi.useRealTimers();
});

describe("starting a PC", () => {
  it("identifies the pending start when Cancel is pressed", async () => {
    snap("Idle");
    const pending = start();
    await controller.stop();
    const { startId } = bridge.invoked(BridgeMethods.sessionStart)[0].payload as { startId: string };
    expect(startId).toBeTruthy();
    expect(bridge.invoked(BridgeMethods.sessionStop)[0].payload).toEqual({ startId });
    bridge.answer();
    await pending;
  });

  it("asks the host once, however often it is pressed", async () => {
    snap("Idle");
    const first = start();
    const second = start();
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(1);
    bridge.answer();
    await Promise.all([first, second]);

    void start();
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(2);
  });

  it("is under way while the host waits for the lost session to be closed", async () => {
    snap("Idle");
    const pending = start();
    snap("Cooldown");
    expect(shown()).toBe("Starting");
    expect(controller.state.cooldownSecLeft).toBe(90);

    // Even when the wait takes longer than it should, a start is not "off".
    await vi.advanceTimersByTimeAsync(95_000);
    expect(shown()).toBe("Starting");

    snap("Starting");
    expect(shown()).toBe("Starting");
    expect(controller.state.cooldownSecLeft).toBeNull();
    bridge.answer();
    await pending;
  });

  it("keeps the same cancellable attempt while the last session closes", async () => {
    snap("Idle");
    const pending = start();
    const { startId } = bridge.lastPayload<{ startId: string }>(BridgeMethods.sessionStart)!;
    snap("Cooldown");
    expect(controller.state.snapshot.startWaits).toBe(true);
    expect(controller.sessionId).toBe(startId);
    snap("Cooldown");
    expect(controller.sessionId).toBe(startId);
    await controller.stop();
    expect(bridge.lastPayload(BridgeMethods.sessionStop)).toEqual({ startId });
    bridge.answer();
    await pending;
    expect(controller.sessionId).toBeUndefined();
  });

  it("lets go of a cancelled start so the next one sends its own id", async () => {
    snap("Idle");
    const first = start();
    const firstId = bridge.lastPayload<{ startId: string }>(BridgeMethods.sessionStart)!.startId;
    await controller.stop();
    const second = start();
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(2);
    const secondId = bridge.lastPayload<{ startId: string }>(BridgeMethods.sessionStart)!.startId;
    expect(secondId).not.toBe(firstId);

    snap("Cooldown");
    expect(controller.sessionId).toBe(secondId);
    bridge.answer();
    await first;
    // The old start ending must not touch the new one.
    expect(controller.sessionId).toBe(secondId);
    expect(controller.state.snapshot.startWaits).toBe(true);
    await controller.stop();
    expect(bridge.lastPayload(BridgeMethods.sessionStop)).toEqual({ startId: secondId });
    bridge.answer();
    await second;
  });

  it("is a normal cooldown again after the waiting start was called off", async () => {
    snap("Idle");
    const pending = start();
    snap("Cooldown");
    bridge.answer();
    await pending;
    expect(shown()).toBe("Cooldown");
  });

  it("is possible after a cooldown that ran out while the Mac slept", async () => {
    snap("Streaming");
    snap("Cooldown");
    expect(shown()).toBe("Cooldown");
    // The timer of the host stands still meanwhile, so it still says "Cooldown".
    vi.setSystemTime(new Date("2026-12-24T12:00:00Z"));
    await vi.advanceTimersByTimeAsync(1000);
    expect(shown()).toBe("Idle");
  });
});
