import { describe, expect, it } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import {
  BridgeEvents,
  BridgeMethods,
  type HostPlanWire,
  type HostSnapshotWire,
  type SessionCurrentWire,
} from "@/bridge/types";
import type { SessionState } from "@/lib/nova/types";
import { FakeBridge } from "./fakeBridge";

const plan: HostPlanWire = {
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

function snapshot(
  state: SessionState,
  updatedAt: string,
  reconnectOffered?: boolean,
): HostSnapshotWire {
  const base: HostSnapshotWire = {
    state,
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    updatedAt,
  };
  return reconnectOffered === undefined ? base : { ...base, reconnectOffered };
}

function settleBootstrap(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

function current(updatedAt: string): SessionCurrentWire {
  return {
    snapshot: snapshot("Ready", updatedAt, true),
    plan,
  };
}

describe("reconnectOffered wire", () => {
  it("hydrates a fresh authenticated Ready session.current for the launch dashboard", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(
      BridgeMethods.sessionCurrent,
      current("2026-12-19T10:00:00.000Z"),
    );
    const controller = new HostSessionController(bridge);

    await settleBootstrap();

    expect(controller.state.hydrated).toBe(true);
    expect(controller.state.plan?.planName).toBe(plan.planName);
    expect(controller.state.snapshot.state).toBe("Ready");
    expect(controller.state.snapshot.reconnectOffered).toBe(true);
    expect(bridge.invoked(BridgeMethods.sessionCurrent)).toHaveLength(1);
    expect(bridge.invoked(BridgeMethods.sessionConnect)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.sessionImportSaved)).toHaveLength(0);
    controller.dispose();
  });

  it("propagates Ready reconnectOffered from live snapshotChanged events", () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Ready", "2026-12-19T10:00:01.000Z", true),
    );
    expect(controller.state.snapshot.reconnectOffered).toBe(true);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Ready", "2026-12-19T10:00:02.000Z", false),
    );
    expect(controller.state.snapshot.reconnectOffered).toBe(false);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Ready", "2026-12-19T10:00:03.000Z", true),
    );
    expect(controller.state.snapshot.reconnectOffered).toBe(true);

    controller.dispose();
  });

  it("routes a simulated reconnect click to session.connect once without session.start", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(
      BridgeMethods.sessionCurrent,
      current("2026-12-19T10:00:00.000Z"),
    );
    const controller = new HostSessionController(bridge);
    await settleBootstrap();

    const settings = controller.state.settings;
    await controller.connect(settings);

    expect(bridge.invoked(BridgeMethods.sessionConnect)).toHaveLength(1);
    expect(bridge.lastPayload(BridgeMethods.sessionConnect)).toEqual({ settings });
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(0);
    controller.dispose();
  });

  it("clears reconnectOffered as soon as the host moves to Streaming", () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Ready", "2026-12-19T10:00:01.000Z", true),
    );
    expect(controller.state.snapshot.reconnectOffered).toBe(true);

    bridge.emit(
      BridgeEvents.snapshotChanged,
      snapshot("Streaming", "2026-12-19T10:00:02.000Z", true),
    );
    expect(controller.state.snapshot.state).toBe("Streaming");
    expect(controller.state.snapshot.reconnectOffered).toBeUndefined();

    controller.dispose();
  });
});
