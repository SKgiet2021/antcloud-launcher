import { afterEach, describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { defaultSchedule } from "@/lib/nova/assemble";
import type { ScheduleConfig, ScheduleState } from "@/lib/nova/types";
import { FakeBridge } from "./fakeBridge";

vi.mock("@/lib/nova/useNova", () => ({
  toast: { error: vi.fn() },
}));

function flush(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

const controllers: HostSessionController[] = [];

async function make(bridge: FakeBridge) {
  const controller = new HostSessionController(bridge);
  controllers.push(controller);
  await flush();
  return { bridge, controller };
}

const initial: ScheduleState = {
  enabled: true,
  mode: "weekly",
  time: "20:00",
  date: null,
  days: [3],
  leadMinutes: 10,
  unusedMinutes: 20,
  nextStartAt: "2026-12-30T19:50:00+00:00",
  nextReadyAt: "2026-12-30T20:00:00+00:00",
  startedByTimer: false,
};

afterEach(() => {
  controllers.forEach((controller) => controller.dispose());
  controllers.length = 0;
});

describe("scheduled start over the bridge", () => {
  it("reads the saved schedule during startup", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.scheduleGet, initial);

    const { controller } = await make(bridge);

    expect(bridge.invoked(BridgeMethods.scheduleGet)).toHaveLength(1);
    expect(controller.state.schedule).toEqual(initial);
  });

  it("adopts schedule.changed from the engine", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    expect(controller.state.schedule).toEqual(defaultSchedule());

    const changed = {
      ...initial,
      nextStartAt: "2027-01-06T19:50:00+00:00",
      nextReadyAt: "2027-01-06T20:00:00+00:00",
      startedByTimer: false,
    };
    bridge.emit(BridgeEvents.scheduleChanged, changed);

    expect(controller.state.schedule).toEqual(changed);
  });

  it("saves the config and shows the host's answer", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    bridge.responses.set(BridgeMethods.scheduleSet, initial);
    const config: ScheduleConfig = {
      enabled: true,
      mode: "weekly",
      time: "20:00",
      date: null,
      days: [3],
      leadMinutes: 10,
      unusedMinutes: 20,
    };

    const state = await controller.setSchedule(config);

    expect(bridge.lastPayload(BridgeMethods.scheduleSet)).toEqual(config);
    expect(state).toEqual(initial);
    expect(controller.state.schedule).toEqual(initial);
  });

  it("skips once with readyAt and can undo with the undo flag", async () => {
    const bridge = new FakeBridge();
    const { controller } = await make(bridge);
    const skipped = {
      ...initial,
      nextStartAt: "2027-01-06T19:50:00+00:00",
      nextReadyAt: "2027-01-06T20:00:00+00:00",
      startedByTimer: false,
    };
    bridge.responses.set(BridgeMethods.scheduleSkip, skipped);

    const state = await controller.skipNextStart(initial.nextReadyAt!);
    expect(bridge.lastPayload(BridgeMethods.scheduleSkip)).toEqual({ readyAt: initial.nextReadyAt });
    expect(state.nextReadyAt).toBe(skipped.nextReadyAt);
    expect(controller.state.schedule.nextReadyAt).toBe(skipped.nextReadyAt);

    bridge.responses.set(BridgeMethods.scheduleSkip, initial);
    await controller.skipNextStart(initial.nextReadyAt!, true);
    expect(bridge.lastPayload(BridgeMethods.scheduleSkip)).toEqual({
      readyAt: initial.nextReadyAt,
      undo: true,
    });
    expect(controller.state.schedule.nextReadyAt).toBe(initial.nextReadyAt);
  });

  it("does not change the shown schedule when saving is refused", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.scheduleGet, initial);
    const { controller } = await make(bridge);
    bridge.failures.set(BridgeMethods.scheduleSet, new Error("scheduleNotSaved"));

    await expect(controller.setSchedule(initial)).rejects.toThrow("scheduleNotSaved");
    expect(controller.state.schedule).toEqual(initial);
  });
});
