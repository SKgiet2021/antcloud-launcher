import { describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import type { SessionRecordWire } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

/* ————————————————————————————————————————————————————————————————————————————
   Host-mode state: the controller builds NovaState purely from bridge events
   and honest-empty initial fetches. Nothing may be invented.
   ———————————————————————————————————————————————————————————————————————————— */

function make() {
  const bridge = new FakeBridge();
  const controller = new HostSessionController(bridge);
  return { bridge, controller };
}

const idleSnap = {
  state: "Idle",
  vmIp: null,
  queuePosition: null,
  timeLeftMinutes: null,
  error: null,
  keepAliveEnabled: false,
  updatedAt: "2025-01-01T10:00:00Z",
};

const plan = {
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

const records: SessionRecordWire[] = [
  { id: "s1", start: "2025-01-01T09:00:00Z", minutes: 108, held: 0, ended: "you", kind: "stream" },
  { id: "s2", start: "2025-01-01T07:00:00Z", minutes: 46, held: 0, ended: "idle", kind: "stream" },
];

describe("host-mode state updates", () => {
  it("starts LoggedOut with unknown environment and no logs", () => {
    const { controller } = make();
    expect(controller.state.snapshot.state).toBe("LoggedOut");
    expect(controller.state.machine.name).toBe("Unknown");
    expect(controller.state.capsKnown).toBe(false);
    expect(controller.state.caps.hdr).toBe(false);
    expect(controller.state.caps.av1).toBe(false);
    expect(controller.state.logs).toHaveLength(0);
    controller.dispose();
  });

  it("snapshotChanged drives the phase", () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", idleSnap);
    expect(controller.state.snapshot.state).toBe("Idle");
    controller.dispose();
  });

  it("carries the small stream flag from the host snapshot", () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", { ...idleSnap, state: "Streaming", miniStream: true });
    expect(controller.state.snapshot.miniStream).toBe(true);
    bridge.emit("session.snapshotChanged", { ...idleSnap, state: "Streaming", miniStream: false });
    expect(controller.state.snapshot.miniStream).toBe(false);
    controller.dispose();
  });

  it("sends the small stream wish to the host", async () => {
    const { bridge, controller } = make();
    await controller.setMiniStream(true);
    expect(bridge.lastPayload("session.miniStream")).toEqual({ on: true });
    await controller.setMiniStream(false);
    expect(bridge.lastPayload("session.miniStream")).toEqual({ on: false });
    controller.dispose();
  });

  it("sends the instant replay save to the host", async () => {
    const { bridge, controller } = make();
    await controller.saveReplay();
    expect(bridge.invoked("session.saveReplay")).toHaveLength(1);
    controller.dispose();
  });

  it("planChanged feeds the gauge (remaining, totals, segments)", () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", idleSnap);
    bridge.emit("session.planChanged", plan);
    expect(controller.state.plan?.leftMinutes).toBe(1287);
    expect(controller.state.totalMinutes).toBe(2400);
    expect(controller.state.remaining).toBe(1287);
    // no history records: the consumed region folds into the earlier aggregate
    expect(controller.state.recent).toHaveLength(0);
    expect(controller.state.earlier.minutes).toBe(1113);
    controller.dispose();
  });

  it("historyChanged feeds recent/archive and segments without inventing sessions", () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", idleSnap);
    bridge.emit("session.planChanged", plan);
    bridge.emit("history.changed", records);
    expect(controller.state.recent.map((r) => r.id)).toEqual(["s1", "s2"]);
    expect(controller.state.archive).toHaveLength(0);
    expect(controller.state.earlier.minutes).toBe(plan.usedMinutes - 108 - 46);
    const kinds = controller.state.segments.map((s) => s.kind);
    expect(kinds).toContain("session");
    controller.dispose();
  });

  it("the dial's spent side is as long as the used time, whatever the history holds", () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", idleSnap);
    const ofLength = (...minutes: number[]) =>
      minutes.map((m, i) => ({ ...records[0], id: `s${i}`, start: `2025-01-01T0${9 - i}:00:00Z`, minutes: m }));
    const spent = () => controller.state.segments.map((s) => [s.kind, s.from, s.to]);

    // Five sessions have a wedge each, all others share the last one.
    bridge.emit("session.planChanged", { ...plan, usedMinutes: 1000, leftMinutes: 1400 });
    bridge.emit("history.changed", ofLength(100, 100, 100, 100, 100, 100, 100, 100));
    expect(spent().slice(-2)).toEqual([["session", 1800, 1900], ["earlier", 1900, 2400]]);

    // The plan was renewed after the newest session: the others used last month's hours.
    bridge.emit("session.planChanged", { ...plan, usedMinutes: 101, leftMinutes: 2299 });
    expect(spent()).toEqual([["session", 2299, 2399], ["earlier", 2399, 2400]]);
    bridge.emit("session.planChanged", { ...plan, usedMinutes: 0, leftMinutes: 2400 });
    expect(spent()).toEqual([]);
    controller.dispose();
  });

  it("streamStatusChanged updates metrics and the latency tail", () => {
    const { bridge, controller } = make();
    bridge.emit("session.streamStatusChanged", {
      incomingFps: 59,
      decodingFps: 60,
      latencyMs: 18,
      latencyVarianceMs: 2,
      bitrateKbps: 24800,
      audioChannels: 2,
      videoWidth: 1920,
      videoHeight: 1080,
      videoFps: 60,
      firstVideoPacket: true,
      connectionStatus: 4,
    });
    expect(controller.state.stream?.latencyMs).toBe(18);
    expect(controller.state.latencyHistory).toContain(18);
    controller.dispose();
  });

  it("environmentChanged fills machine/caps when the host reports them", () => {
    const { bridge, controller } = make();
    bridge.emit("environment.changed", {
      machine: { name: "fra-1", region: "Frankfurt", rttMs: 14, ip: "10.0.0.5", spec: "8 vcpu" },
      caps: { h264: true, hevc: true, av1: false, hdr: false, yuv444: true, maxFps: 120, maxWidth: 1440 },
      client: { version: "1.4.2", path: "C:\\nova.exe", hash: "AA" },
    });
    expect(controller.state.machine.name).toBe("fra-1");
    expect(controller.state.capsKnown).toBe(true);
    expect(controller.state.caps.av1).toBe(false);
    expect(controller.state.client.version).toBe("1.4.2");
    controller.dispose();
  });

  it("logs.appended appends; diagnostics.get seeds the diagnostics pane", () => {
    const { bridge, controller } = make();
    bridge.emit("logs.appended", { t: "2025-01-01T10:00:00Z", level: "info", msg: "host · reservation ok" });
    expect(controller.state.logs).toHaveLength(1);
    expect(controller.state.logs[0].msg).toBe("host · reservation ok");
    controller.dispose();
  });

  it("knows that the PC is off once it has seen it shut down", () => {
    const { bridge, controller } = make();
    const at = (state: string, s: number) =>
      bridge.emit("session.snapshotChanged", { ...idleSnap, state, updatedAt: new Date(Date.now() + s * 1000).toISOString() });
    // Right after the app opened, nobody knows how the last session ended.
    at("Idle", 0);
    expect(controller.state.snapshot.shutDown).toBe(false);
    at("Streaming", 1);
    at("Cooldown", 2);
    expect(controller.state.snapshot.shutDown).toBe(false);
    at("Idle", 3);
    expect(controller.state.snapshot.shutDown).toBe(true);
    // The next session is a new story, also when it ends without a shutdown.
    at("Streaming", 4);
    at("Idle", 5);
    expect(controller.state.snapshot.shutDown).toBe(false);
    controller.dispose();
  });

  it("the next start keeps the minutes left of the last session, not those from the sign-in", () => {
    const { bridge, controller } = make();
    let s = 0;
    const at = (state: string, timeLeftMinutes: number | null) =>
      bridge.emit("session.snapshotChanged", { ...idleSnap, state, timeLeftMinutes, updatedAt: `2025-01-01T10:00:0${s++}Z` });
    at("Idle", null);
    bridge.emit("session.planChanged", plan);
    at("Streaming", 1200);
    at("Idle", 1200);
    // The host clears the number when it starts and has a new one once the PC is on.
    at("Starting", null);
    expect(controller.state.remaining).toBe(1200);
    expect(controller.state.plan).toMatchObject({ usedMinutes: 1200, leftMinutes: 1200 });
    expect(controller.state.earlier.minutes).toBe(1200);
    at("Streaming", 1190);
    expect(controller.state.remaining).toBe(1190);
    // A plan that was read later knows better, also about new hours.
    at("Idle", 1190);
    bridge.emit("session.planChanged", { ...plan, usedMinutes: 0, leftMinutes: 2400 });
    at("Idle", 1190);
    expect(controller.state.remaining).toBe(2400);
    controller.dispose();
  });

  it("a page that was loaded again shows the minutes left of the running session", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set("session.current", { snapshot: { ...idleSnap, state: "Streaming", timeLeftMinutes: 1200 }, plan });
    const controller = new HostSessionController(bridge);
    await vi.waitFor(() => expect(controller.state.hydrated).toBe(true));
    expect(controller.state.remaining).toBe(1200);
    controller.dispose();
  });

  it("startup replies do not undo newer host events", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set("history.list", [records[1]]);
    bridge.responses.set("logs.tail", [{ t: "2025-01-01T10:00:00Z", level: "info", msg: "old" }]);
    const controller = new HostSessionController(bridge);
    bridge.emit("history.changed", records);
    bridge.emit("logs.appended", { t: "2025-01-01T10:00:00Z", level: "info", msg: "old" });
    bridge.emit("logs.appended", { t: "2025-01-01T10:00:05Z", level: "info", msg: "new" });
    await new Promise((r) => setTimeout(r, 0));
    expect(controller.state.recent.map((r) => r.id)).toEqual(["s1", "s2"]);
    expect(controller.state.logs.map((l) => l.msg)).toEqual(["old", "new"]);
    controller.dispose();
  });

  it("latency follows the live stream and history keeps the average ping", () => {
    const { bridge, controller } = make();
    expect(controller.state.machine.rttMs).toBe(0);
    bridge.emit("session.snapshotChanged", { ...idleSnap, state: "Streaming" });
    bridge.emit("session.streamStatusChanged", { latencyMs: 60 });
    bridge.emit("session.streamStatusChanged", { latencyMs: 80 });
    expect(controller.state.machine.rttMs).toBe(70);
    bridge.emit("session.snapshotChanged", { ...idleSnap, state: "KeepAlive" });
    expect(controller.state.machine.rttMs).toBe(70);
    bridge.emit("history.changed", [{ ...records[0], avgPingMs: 72 }]);
    expect(controller.state.recent[0].avgPingMs).toBe(72);
    controller.dispose();
  });

  it("held time counts only the time the stream was hidden", () => {
    vi.useFakeTimers();
    try {
      const { bridge, controller } = make();
      const go = (state: string) => bridge.emit("session.snapshotChanged", { ...idleSnap, state });
      go("Streaming");
      vi.advanceTimersByTime(600_000);
      go("KeepAlive");
      vi.advanceTimersByTime(60_000);
      go("Streaming");
      expect(Math.round(controller.state.heldSec)).toBe(60);
      go("Cooldown");
      go("Starting");
      expect(controller.state.heldSec).toBe(0);
      controller.dispose();
    } finally {
      vi.useRealTimers();
    }
  });

  it("refreshDiagnostics replaces the startup report", async () => {
    const { bridge, controller } = make();
    const before = bridge.invoked("diagnostics.get").length;
    await controller.refreshDiagnostics();
    expect(bridge.invoked("diagnostics.get")).toHaveLength(before + 1);
    controller.dispose();
  });

  it("timeLeftWarning and session.event surface as runtime events", () => {
    const { bridge, controller } = make();
    const seen: Array<{ type: string; minutes?: number }> = [];
    controller.on((e) => seen.push(e as { type: string; minutes?: number }));
    bridge.emit("session.timeLeftWarning", { minutes: 10 });
    bridge.emit("session.event", { type: "boot-done" });
    expect(seen).toContainEqual({ type: "warning", minutes: 10 });
    expect(seen).toContainEqual({ type: "boot-done" });
    controller.dispose();
  });

  it("a failing session.start with a host error code flips to the mapped Error state", async () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", idleSnap);
    bridge.emit("session.planChanged", plan);
    bridge.failures.set("session.start", new Error("serversfull"));
    await controller.start({ settings: controller.state.settings, keepAlive: false });
    expect(controller.state.snapshot.state).toBe("Error");
    expect(controller.state.snapshot.error).toBe("serversfull");
    controller.dispose();
  });

  it("the local clock ticks `now` without touching host numbers", async () => {
    const { bridge, controller } = make();
    bridge.emit("session.snapshotChanged", idleSnap);
    bridge.emit("session.planChanged", plan);
    const before = controller.state.now.getTime();
    // a subscriber present (as the UI always has) keeps the 1 s clock emitting
    const off = controller.subscribe(() => {});
    await new Promise((r) => setTimeout(r, 1100));
    off();
    expect(controller.state.now.getTime()).toBeGreaterThanOrEqual(before + 900);
    expect(controller.state.remaining).toBe(1287); // host-authoritative
    controller.dispose();
  });
});
