import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import {
  BridgeEvents,
  BridgeMethods,
  type HostSnapshotWire,
} from "@/bridge/types";
import { mapHostError } from "@/lib/nova/errorMap";
import { FakeBridge } from "./fakeBridge";

const toastMocks = vi.hoisted(() => ({ error: vi.fn() }));
vi.mock("@/lib/nova/useNova", () => ({ toast: toastMocks }));

function flush(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

function snapshot(
  state: string,
  updatedAt: string,
  extra: Partial<HostSnapshotWire> = {},
): HostSnapshotWire {
  return {
    state: state as HostSnapshotWire["state"],
    vmIp: "10.0.0.5",
    queuePosition: null,
    timeLeftMinutes: 100,
    error: null,
    keepAliveEnabled: false,
    updatedAt,
    ...extra,
  };
}

let controllers: HostSessionController[] = [];

function make(bridge: FakeBridge = new FakeBridge()) {
  const controller = new HostSessionController(bridge);
  controllers.push(controller);
  return { bridge, controller };
}

beforeEach(() => {
  toastMocks.error.mockReset();
});

afterEach(() => {
  controllers.forEach((c) => c.dispose());
  controllers = [];
});

const plan = {
  planName: "Pro",
  subscriptionStatus: "active",
  renewDate: "2026-01-01T00:00:00Z",
  totalMinutes: 2400,
  usedMinutes: 100,
  leftMinutes: 2300,
  daysLeft: 6,
  isNightPlan: false,
  isBasic: false,
  isPaid: true,
};

describe("a failed call does not invent an Error state", () => {
  it("adopts the host's current snapshot and shows a message when the PC is still on", async () => {
    const bridge = new FakeBridge();
    const { controller } = make(bridge);
    await flush();
    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("KeepAlive", "2026-01-01T10:00:00.000Z", { keepAliveEnabled: true }),
    );
    bridge.failures.set(BridgeMethods.sessionConnect, new Error("offline"));
    bridge.responses.set(BridgeMethods.sessionCurrent, {
      snapshot: snapshot("KeepAlive", "2026-01-01T10:00:01.000Z", { keepAliveEnabled: true }),
      plan,
    });

    await controller.connect(controller.state.settings);

    expect(controller.state.snapshot.state).toBe("KeepAlive");
    expect(controller.state.snapshot.error).toBeNull();
    expect(toastMocks.error).toHaveBeenCalledTimes(1);
    expect(toastMocks.error).toHaveBeenCalledWith("Antcloud can't be reached", expect.any(String));
  });
});

describe("history comes back after signing out and in again", () => {
  it("reads history.list again after login and fills recent sessions", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.historyList, [
      { id: "s1", start: "2025-01-01T09:00:00Z", minutes: 30, held: 0, ended: "you", kind: "stream" },
    ]);
    bridge.responses.set(BridgeMethods.sessionLogin, plan);
    const { controller } = make(bridge);
    await flush();
    expect(controller.state.recent).toHaveLength(1);

    await controller.logout();
    expect(controller.state.recent).toHaveLength(0);
    await controller.login("ada@example.test", "secret");

    expect(bridge.invoked(BridgeMethods.historyList)).toHaveLength(2);
    expect(controller.state.recent.map((r) => r.id)).toEqual(["s1"]);
  });
});

describe("unknown errors stay unknown", () => {
  it("maps unknown to unknown and inactive: unknown to vmissue", () => {
    expect(mapHostError("unknown")).toBe("unknown");
    expect(mapHostError("inactive: unknown")).toBe("vmissue");
  });
});
