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

function snapshot(state: SessionState, updatedAt: string): HostSnapshotWire {
  return {
    state,
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    updatedAt,
  };
}

function settleBootstrap(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

class DelayedCurrentBridge extends FakeBridge {
  constructor(private readonly currentResponse: Promise<unknown>) {
    super();
  }

  override async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    if (method === BridgeMethods.sessionCurrent) return this.currentResponse as Promise<T>;
    return super.invoke<T>(method, payload);
  }
}

describe("session restore bootstrap", () => {
  it("restores a current Streaming session without saved login or stream commands", async () => {
    const bridge = new FakeBridge();
    const current: SessionCurrentWire = {
      snapshot: snapshot("Streaming", "2025-01-01T10:00:00.000Z"),
      plan,
    };
    bridge.responses.set(BridgeMethods.sessionCurrent, current);
    const controller = new HostSessionController(bridge);

    await settleBootstrap();

    expect(controller.state.snapshot.state).toBe("Streaming");
    expect(controller.state.plan?.planName).toBe(plan.planName);
    expect(bridge.invoked(BridgeMethods.sessionCurrent)).toHaveLength(1);
    expect(bridge.invoked(BridgeMethods.sessionImportSaved)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.sessionConnect)).toHaveLength(0);
    controller.dispose();
  });

  it("keeps Streaming when an older Ready snapshot arrives later", () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", "2025-01-01T10:00:02.000Z"));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", "2025-01-01T10:00:01.000Z"));

    expect(controller.state.snapshot.state).toBe("Streaming");
    controller.dispose();
  });

  it("accepts a Ready snapshot with a newer updatedAt", () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", "2025-01-01T10:00:02.000Z"));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", "2025-01-01T10:00:03.000Z"));

    expect(controller.state.snapshot.state).toBe("Ready");
    expect(controller.state.snapshot.updatedAt).toBe("2025-01-01T10:00:03.000Z");
    controller.dispose();
  });

  it("falls back to importSaved when an older host lacks session.current", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.sessionImportSaved, plan);
    const controller = new HostSessionController(bridge);

    await settleBootstrap();

    expect(bridge.invoked(BridgeMethods.sessionCurrent)).toHaveLength(1);
    expect(bridge.invoked(BridgeMethods.sessionImportSaved)).toHaveLength(1);
    expect(controller.state.plan?.planName).toBe(plan.planName);
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.sessionConnect)).toHaveLength(0);
    controller.dispose();
  });

  it("does not let an older startup response overwrite a newer Streaming event", async () => {
    let resolveCurrent: ((value: unknown) => void) | undefined;
    const pending = new Promise<unknown>((resolve) => {
      resolveCurrent = resolve;
    });
    const bridge = new DelayedCurrentBridge(pending);
    const controller = new HostSessionController(bridge);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", "2025-01-01T10:00:02.000Z"));
    const olderCurrent: SessionCurrentWire = {
      snapshot: snapshot("Ready", "2025-01-01T10:00:01.000Z"),
      plan,
    };
    resolveCurrent?.(olderCurrent);
    await settleBootstrap();

    expect(controller.state.snapshot.state).toBe("Streaming");
    controller.dispose();
  });

  it("preserves plan changes that arrive while startup state is hydrating", async () => {
    let resolveCurrent: ((value: unknown) => void) | undefined;
    const pending = new Promise<unknown>((resolve) => {
      resolveCurrent = resolve;
    });
    const bridge = new DelayedCurrentBridge(pending);
    const controller = new HostSessionController(bridge);
    const newerPlan: HostPlanWire = { ...plan, planName: "Changed during hydration", leftMinutes: 42 };

    bridge.emit(BridgeEvents.planChanged, newerPlan);
    const current: SessionCurrentWire = {
      snapshot: snapshot("Streaming", "2025-01-01T10:00:02.000Z"),
      plan,
    };
    resolveCurrent?.(current);
    await settleBootstrap();

    expect(controller.state.plan?.planName).toBe(newerPlan.planName);
    expect(controller.state.plan?.leftMinutes).toBe(newerPlan.leftMinutes);
    expect(bridge.invoked(BridgeMethods.sessionImportSaved)).toHaveLength(0);
    controller.dispose();
  });

  it("opens without waiting for the server status and fills it in later", async () => {
    let answer!: (env: unknown) => void;
    const env = new Promise<unknown>((resolve) => (answer = resolve));
    const bridge = new FakeBridge();
    const invoke = bridge.invoke.bind(bridge);
    bridge.invoke = (async (method: string, payload?: unknown) =>
      method === BridgeMethods.environmentGet ? env : invoke(method, payload)) as typeof bridge.invoke;
    bridge.responses.set(BridgeMethods.sessionImportSaved, plan);
    const controller = new HostSessionController(bridge);

    await settleBootstrap();
    expect(controller.state.hydrated).toBe(true);
    expect(controller.state.plan?.leftMinutes).toBe(plan.leftMinutes);

    answer({ machine: null, caps: null, client: null, maintenance: "full" });
    await settleBootstrap();
    expect(controller.state.flags.maintenance).toBe("full");
    controller.dispose();
  });
});
