import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

/** A host that answers session.start only when the test says so. */
class SlowStartBridge extends FakeBridge {
  answer: () => void = () => {};
  override async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    if (method === BridgeMethods.sessionStart) {
      this.invokes.push({ method, payload });
      await new Promise<void>((resolve) => (this.answer = resolve));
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
