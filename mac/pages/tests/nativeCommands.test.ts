import { describe, expect, it } from "vitest";
import { appMenuState, isWaiting, menuState } from "../src/components/nova/NativeCommands";

describe("menuState", () => {
  it("offers only a start while the PC is off", () => {
    expect(menuState("Idle", undefined, false)).toMatchObject({
      signedIn: true,
      canStart: true,
      machineOn: false,
      streaming: false,
      recording: "Idle",
    });
  });

  it.each(["Starting", "Booting", "Ready", "Connecting", "Streaming", "KeepAlive"] as const)(
    "counts %s as a PC that is on",
    (state) => {
      expect(menuState(state, "Idle", false)).toMatchObject({ machineOn: true, canStart: false });
    },
  );

  it("does not count a start that waits for a free PC as a PC that is on", () => {
    expect(isWaiting({ state: "Starting", queuePosition: -1 })).toBe(true);
    expect(isWaiting({ state: "Starting", queuePosition: 3 })).toBe(true);
    expect(isWaiting({ state: "Starting", queuePosition: null, startWaits: true })).toBe(true);
    expect(isWaiting({ state: "Starting", queuePosition: null })).toBe(false);
    expect(isWaiting({ state: "Booting", queuePosition: -1 })).toBe(false);
    expect(isWaiting({ state: "Booting", queuePosition: 3 })).toBe(true);
    expect(isWaiting({ state: "Booting", queuePosition: 0 })).toBe(false);
    expect(isWaiting({ state: "Booting", queuePosition: null })).toBe(false);
    expect(menuState("Starting", "Idle", false, false, true)).toMatchObject({
      machineOn: false,
      waiting: true,
      canStart: false,
    });
  });

  it("counts a numbered place in line while the PC shows Booting as waiting, not on", () => {
    const waiting = isWaiting({ state: "Booting", queuePosition: 3 });
    const items = menuState("Booting", "Idle", false, false, waiting);
    expect(items).toMatchObject({ machineOn: false, waiting: true, canStart: false });
    expect(appMenuState(items, "s-1", false)).toMatchObject({ waiting: true, startWaits: true });

    const booting = menuState("Booting", "Idle", false, false, isWaiting({ state: "Booting", queuePosition: null }));
    expect(booting).toMatchObject({ machineOn: true, waiting: false, canStart: false });
    expect(appMenuState(booting, "s-1", false).startWaits).toBe(false);
  });

  it("tells the app a start waits in line too, not only during the cooldown", () => {
    const items = menuState("Starting", "Idle", false, false, true);
    expect(appMenuState(items, "s-1", false)).toMatchObject({
      sessionId: "s-1",
      waiting: true,
      startWaits: true,
    });
    expect(appMenuState(menuState("Idle", "Idle", false), "s-1", false).startWaits).toBe(false);
    expect(appMenuState(menuState("Starting", "Idle", false), undefined, true).startWaits).toBe(true);
  });

  it("passes on the recording and hides a failed one", () => {
    expect(menuState("Streaming", "Paused", true)).toMatchObject({ recording: "Paused", microphone: true });
    expect(menuState("Streaming", "Error", false).recording).toBe("Idle");
  });

  it("offers nothing while signed out", () => {
    expect(menuState("LoggedOut", undefined, false)).toMatchObject({ signedIn: false, canStart: false });
    expect(menuState("Error", undefined, false).machineOn).toBe(false);
    // The app then asks before it quits, and Stop can be chosen.
    expect(menuState("Error", undefined, false, true)).toMatchObject({ machineOn: true, canStart: true });
  });

  it("ticks the small stream only while streaming", () => {
    expect(menuState("Streaming", "Idle", false, false, false, true)).toMatchObject({ mini: true });
    expect(menuState("KeepAlive", "Idle", false, false, false, true)).toMatchObject({ mini: false });
    expect(menuState("Idle", undefined, false)).toMatchObject({ mini: false });
  });
});
