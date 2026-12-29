import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { HostSessionController } from "@/bridge/hostSessionController";
import { justEnded } from "@/lib/nova/format";
import type { SessionState } from "@/lib/nova/types";
import { whileShown } from "@/lib/nova/onScreen";
import { LINK_POLL_MS, useLinkStatus } from "@/lib/nova/useLinkStatus";
import { FakeBridge } from "./fakeBridge";

/* The app stays open all day. What nobody can see must not cost anything, and
   nothing may be late or wrong because of that. */

const START = new Date("2026-01-01T10:00:00Z");

const plan = {
  planName: "Supultimate",
  subscriptionStatus: "active",
  renewDate: "2026-02-01T00:00:00Z",
  totalMinutes: 2400,
  usedMinutes: 1113,
  leftMinutes: 1287,
  daysLeft: 31,
  isNightPlan: false,
  isBasic: false,
  isPaid: true,
};

let hidden = false;
function setHidden(value: boolean) {
  hidden = value;
  document.dispatchEvent(new Event("visibilitychange"));
}

beforeEach(() => {
  vi.useFakeTimers({ now: START });
  hidden = false;
  vi.spyOn(document, "hidden", "get").mockImplementation(() => hidden);
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
  delete (window as unknown as { nova?: unknown }).nova;
});

const snap = (state: SessionState, extra: object = {}) => ({
  state,
  vmIp: null,
  queuePosition: null,
  timeLeftMinutes: null,
  error: null,
  keepAliveEnabled: false,
  updatedAt: new Date().toISOString(),
  ...extra,
});

/** A signed-in host in this state, and how often the pages were told to draw. */
async function open(state: SessionState, ownPlan: object = {}) {
  const bridge = new FakeBridge();
  const controller = new HostSessionController(bridge);
  await vi.advanceTimersByTimeAsync(0);
  bridge.emit("session.planChanged", { ...plan, ...ownPlan });
  bridge.emit("session.snapshotChanged", snap(state));
  const draws = vi.fn();
  controller.subscribe(draws);
  return { bridge, controller, draws };
}

describe("what the pages cost while nothing happens", () => {
  it("a PC that is off: once a minute, not once a second", async () => {
    const { controller, draws } = await open("Idle");
    await vi.advanceTimersByTimeAsync(10 * 60_000);
    expect(draws.mock.calls.length).toBeLessThanOrEqual(10);
    controller.dispose();
  });

  it("the date still changes at midnight, to the second", async () => {
    const midnight = new Date(START);
    midnight.setHours(24, 0, 0, 0);
    vi.setSystemTime(midnight.getTime() - 5500);
    const { controller, draws } = await open("Idle");
    await vi.advanceTimersByTimeAsync(5000);
    expect(draws).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(1000);
    expect(draws).toHaveBeenCalledTimes(1);
    expect(controller.state.now.getDate()).toBe(midnight.getDate());
    controller.dispose();
  });

  it("a session that just ended leaves Home after two minutes, to the second", async () => {
    vi.setSystemTime(START.getTime() + 20_500); // so that it is over in the middle of a minute
    const { bridge, controller, draws } = await open("Idle");
    const start = new Date(START.getTime() + 20_000 - 3 * 60_000).toISOString();
    bridge.emit("history.changed", [{ id: "s", start, minutes: 3, held: 0, ended: "you", kind: "stream" }]);
    const shown = () => justEnded(controller.state.recent[0], controller.state.now);
    await vi.advanceTimersByTimeAsync(119_000);
    expect(shown()).toBe(true);
    draws.mockClear();
    await vi.advanceTimersByTimeAsync(1000);
    expect(shown()).toBe(false);
    expect(draws).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(30_000);
    expect(draws).toHaveBeenCalledTimes(1);
    controller.dispose();
  });

  it.each(["Streaming", "KeepAlive", "Ready"] as const)("a clock on screen runs every second: %s", async (state) => {
    const { controller, draws } = await open(state);
    await vi.advanceTimersByTimeAsync(20_000);
    expect(draws.mock.calls.length).toBeGreaterThanOrEqual(20);
    controller.dispose();
  });

  it("a window that nobody can see is not drawn for the seconds, and is right at once when it is back", async () => {
    const { controller, draws } = await open("Streaming");
    setHidden(true);
    await vi.advanceTimersByTimeAsync(10 * 60_000 + 400);
    expect(draws.mock.calls.length).toBeLessThanOrEqual(21); // a minute of the clock, a minute of the plan
    draws.mockClear();
    setHidden(false);
    expect(draws).toHaveBeenCalledTimes(1);
    expect(controller.state.sessionSec).toBeCloseTo(600.4, 1);
    controller.dispose();
  });

  it("numbers of the stream do not draw a hidden window either", async () => {
    const { bridge, controller, draws } = await open("Streaming");
    setHidden(true);
    for (let i = 0; i < 50; i++) bridge.emit("session.streamStatusChanged", { latencyMs: 20 + i });
    expect(draws).not.toHaveBeenCalled();
    setHidden(false);
    expect(controller.state.stream?.latencyMs).toBe(69);
    expect(draws).toHaveBeenCalledTimes(1);
    controller.dispose();
  });

  it.each([1, 2, 8])("the graphs hold the last two minutes with %i numbers a second", async (pace) => {
    const { bridge, controller, draws } = await open("Streaming");
    for (let i = 1; i <= 300 * pace; i++) {
      await vi.advanceTimersByTimeAsync(1000 / pace);
      bridge.emit("session.streamStatusChanged", { latencyMs: i, bitrateKbps: i * 1000 });
    }
    const last = 300 * pace;
    for (const values of [controller.state.latencyHistory, controller.state.bitrateHistory]) {
      expect(values).toHaveLength(120 * pace);
      expect(values[0]).toBe(last - 120 * pace + 1);
      expect(values.at(-1)).toBe(last);
    }
    expect(draws.mock.calls.length).toBeLessThanOrEqual(300 + last); // the clock and the messages, no more
    // Nothing new: the old numbers leave the graph as well.
    await vi.advanceTimersByTimeAsync(121_000);
    expect(controller.state.latencyHistory).toEqual([]);
    controller.dispose();
  });

  it("the ping of the last speed test is on the pages as soon as the host has told it", async () => {
    const { bridge, controller, draws } = await open("Idle");
    bridge.responses.set("speedtest.status", { verdict: "good", latencyMs: 31 });
    await controller.lastSpeedTest();
    expect(draws).toHaveBeenCalledTimes(1);
    expect(controller.state.machine.rttMs).toBe(31);
    controller.dispose();
  });

  it("the last ten minutes are noticed in the same second behind another window", async () => {
    const { bridge, controller } = await open("Streaming", { totalMinutes: 12, usedMinutes: 0, leftMinutes: 12 });
    const seen: Array<[number, number]> = [];
    controller.subscribe(() => seen.push([Math.ceil(controller.state.remaining - 1e-6), Date.now() - START.getTime()]));
    setHidden(true);
    for (let i = 0; i < 180; i++) {
      await vi.advanceTimersByTimeAsync(1000);
      bridge.emit("session.streamStatusChanged", { latencyMs: 20 }); // must not swallow the change
    }
    const ten = seen.find(([minutes]) => minutes <= 10);
    expect(ten?.[1]).toBeLessThanOrEqual(121_000);
    controller.dispose();
  });

  it("what the host says is told at once behind another window", async () => {
    const { bridge, controller, draws } = await open("Streaming");
    setHidden(true);
    bridge.emit("session.snapshotChanged", snap("Streaming", { timeLeftMinutes: 10 }));
    expect(draws).toHaveBeenCalledTimes(1);
    expect(controller.state.remaining).toBe(10);
    bridge.emit("session.snapshotChanged", snap("KeepAlive", { timeLeftMinutes: 10 }));
    expect(draws).toHaveBeenCalledTimes(2);
    controller.dispose();
  });

  it("a cooldown that ends by the clock is told in the background", async () => {
    const { controller, draws } = await open("Cooldown");
    setHidden(true);
    await vi.advanceTimersByTimeAsync(91_000);
    draws.mockClear();
    await vi.advanceTimersByTimeAsync(3000);
    expect(controller.state.snapshot.state).toBe("Idle");
    expect(draws).toHaveBeenCalled();
    controller.dispose();
  });
});

describe("the state of the link", () => {
  it("is not asked for while nobody can see it, and at once when the window is back", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set("link.status", { available: true, state: "connected", canSignIn: false });
    (window as unknown as { nova?: unknown }).nova = bridge;
    const Row = () => <>{useLinkStatus()?.state}</>;
    const root = createRoot(document.createElement("div"));
    await act(async () => root.render(<Row />));
    await act(async () => vi.advanceTimersByTimeAsync(LINK_POLL_MS * 2));
    expect(bridge.invoked("link.status")).toHaveLength(3);

    setHidden(true);
    await act(async () => vi.advanceTimersByTimeAsync(60 * 60_000));
    expect(bridge.invoked("link.status")).toHaveLength(3);

    await act(async () => setHidden(false));
    expect(bridge.invoked("link.status")).toHaveLength(4);
    await act(async () => vi.advanceTimersByTimeAsync(LINK_POLL_MS));
    expect(bridge.invoked("link.status")).toHaveLength(5);

    await act(async () => root.unmount());
    setHidden(true);
    setHidden(false);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(bridge.invoked("link.status")).toHaveLength(5);
  });
});

describe("a timer for the screen", () => {
  it("rests while the window cannot be seen, runs at once when it is back, and ends for good", () => {
    const run = vi.fn();
    setHidden(true);
    const stop = whileShown(run, 1000);
    vi.advanceTimersByTime(60_000);
    expect(run).not.toHaveBeenCalled();
    setHidden(false);
    expect(run).toHaveBeenCalledTimes(1);
    vi.advanceTimersByTime(3000);
    expect(run).toHaveBeenCalledTimes(4);
    stop();
    setHidden(true);
    setHidden(false);
    vi.advanceTimersByTime(60_000);
    expect(run).toHaveBeenCalledTimes(4);
  });

  it("can be ended by its own call", () => {
    let calls = 0;
    const stop = whileShown(() => {
      calls++;
      stop();
    }, 1000);
    setHidden(true);
    setHidden(false);
    vi.advanceTimersByTime(60_000);
    expect(calls).toBe(1);
  });
});
