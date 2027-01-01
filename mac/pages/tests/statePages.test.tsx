import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { BridgeMethods } from "@/bridge/types";
import { STOP_NOT_CONNECTED, STOP_NOT_SENT } from "@/lib/nova/failureText";
import { FakeBridge } from "./fakeBridge";

class StartingBridge extends FakeBridge {
  override async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    if (method === BridgeMethods.sessionStart) push("Starting");
    return super.invoke<T>(method, payload);
  }
}

let bridge: FakeBridge;
let NovaApp: ComponentType;
let actions: typeof import("@/lib/nova/sessionActions");
let root: Root | null = null;
let box: HTMLDivElement | null = null;
let clock = Date.now();

const tick = (ms = 80) => act(async () => void (await new Promise((resolve) => setTimeout(resolve, ms))));

beforeAll(async () => {
  bridge = new StartingBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
  actions = await import("@/lib/nova/sessionActions");
  bridge.emit("session.planChanged", {
    planName: "Pro",
    subscriptionStatus: "active",
    renewDate: "2027-01-01T00:00:00Z",
    totalMinutes: 2400,
    usedMinutes: 100,
    leftMinutes: 2300,
    daysLeft: 6,
    isNightPlan: false,
    isBasic: false,
    isPaid: true,
  });
});
beforeEach(() => {
  bridge.invokes = [];
  bridge.responses.delete(BridgeMethods.sessionStop);
  actions.takeStartAgain();
  actions.forgetStartWish();
});
afterEach(() => {
  act(() => root?.unmount());
  box?.remove();
  root = null;
  box = null;
});

function push(state: string, error: string | null = null, more: object = {}) {
  bridge.emit("session.snapshotChanged", {
    state,
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error,
    keepAliveEnabled: false,
    updatedAt: new Date((clock += 10)).toISOString(),
    ...more,
  });
}
const change = async (state: string, error: string | null = null) => {
  await act(async () => push(state, error));
  await tick();
};
const open = async (hash: string) => {
  window.location.hash = hash;
  await tick();
};
async function show(state: string, hash: string, error: string | null = null, more: object = {}) {
  push(state, error, more);
  window.location.hash = hash;
  box = document.body.appendChild(document.createElement("div"));
  root = createRoot(box);
  await act(async () => root!.render(<NovaApp />));
  await tick(200);
}
const here = () => window.location.hash;
const starts = () => bridge.invoked(BridgeMethods.sessionStart).length;
const button = (label: string) =>
  [...box!.querySelectorAll("button")].find((b) => b.textContent?.trim() === label);

describe("a page that shows a state", () => {
  it.each([
    ["Streaming", "#/streaming"],
    ["KeepAlive", "#/keepalive"],
    ["Cooldown", "#/cooldown"],
    ["Error", "#/errors/offline"],
  ])("does not come back once %s is over", async (state, page) => {
    await show(state, page, state === "Error" ? "offline" : null);
    expect(here()).toBe(page);
    await open("#/settings");
    await change("Idle");
    expect(here()).toBe("#/settings");
    await open(page);
    expect(here()).toBe("#/");
    expect(starts()).toBe(0);
  });

  it("gives way to the page of what is going on now", async () => {
    await show("Streaming", "#/streaming");
    await open("#/settings");
    await change("KeepAlive");
    expect(here()).toBe("#/keepalive");
    await open("#/streaming");
    expect(here()).toBe("#/keepalive");
  });

  it("changes when one problem is followed by another", async () => {
    await show("Error", "#/errors/vmissue", "vmissue");
    await change("Error", "offline");
    expect(here()).toBe("#/errors/offline");
  });

  it("is left with one press of Back, wherever the session went", async () => {
    await show("Idle", "#/");
    const before = window.history.length;
    await change("Starting");
    await change("Booting");
    await change("Ready");
    await change("Connecting");
    await change("Streaming");
    await change("KeepAlive");
    expect(here()).toBe("#/keepalive");
    expect(window.history.length).toBe(before + 1);
  });
});

describe("a problem that came while the PC was on", () => {
  const stillOn = "may still be on";

  it.each(["unknown", "offline", "serverProblem"])("says so and offers to stop it (%s)", async (error) => {
    await show("Ready", "#/launch");
    await change("Connecting");
    await change("Error", error);
    expect(here()).toBe(`#/errors/${error}`);
    expect(box!.textContent).toContain(stillOn);
    expect(box!.textContent).not.toContain("wasn't started");
    await act(async () => button("Stop PC")!.click());
    await tick();
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(1);
  });

  it.each([
    ["Starting", "serverProblem"], // it never came on
    ["Ready", "planover"], // Antcloud ended the session itself
  ])("says nothing of the kind in other cases (%s, %s)", async (before, error) => {
    await show(before, "#/launch");
    await change("Error", error);
    expect(box!.textContent).not.toContain(stillOn);
    expect(button("Stop PC")).toBeUndefined();
  });

  it("is settled by going Home: the host knows whether the PC is still on", async () => {
    await show("Connecting", "#/launch");
    await change("Error", "unknown");
    await open("#/logs");
    expect(bridge.invoked(BridgeMethods.sessionDismissError)).toHaveLength(0);
    await open("#/");
    expect(bridge.invoked(BridgeMethods.sessionDismissError)).toHaveLength(1);
    await change("Ready");
    expect(here()).toBe("#/launch");
    expect(box!.textContent).toContain("Your PC is ready");
    expect(button("Stop PC")).toBeTruthy();
  });
});

describe("a stop that did not reach the server", () => {
  it("stays on the reconnect offer and says this Mac was not connected", async () => {
    bridge.responses.set(BridgeMethods.sessionStop, { sent: false, cancelled: false });
    await show("Ready", "#/launch", null, { reconnectOffered: true });
    expect(box!.textContent).toContain("Your PC is already running");
    expect(box!.textContent).toContain("To stop it, connect first, or stop it on that device.");

    await act(async () => button("Stop PC")!.click());
    await tick();
    expect(here()).toBe("#/launch");
    expect(box!.textContent).toContain("Your PC is already running");
    expect(box!.textContent).toContain(STOP_NOT_CONNECTED);
  });

  it("says on Cooldown that the stop may not have arrived, and keeps counting down", async () => {
    bridge.responses.set(BridgeMethods.sessionStop, { sent: false, cancelled: false });
    await show("Streaming", "#/streaming");
    await act(async () => button("Stop PC")!.click());
    await tick();
    expect(box!.textContent).toContain(STOP_NOT_SENT);
    expect(here()).toBe("#/streaming");

    await change("Cooldown", "stopNotSent");
    expect(here()).toBe("#/cooldown");
    expect(box!.querySelector(".flow-title")?.textContent).toBe("Your PC may still be on");
    expect(box!.querySelector(".cool-note")?.textContent).toBe(STOP_NOT_SENT);
    expect(box!.textContent).toContain("May still be on");
    expect(box!.textContent).not.toContain("Stop not sent");
    expect(button("Start PC")!.disabled).toBe(true);
  });
});

describe("a PC that stays on", () => {
  it("says how much data that takes, as the host reports it", async () => {
    await show("KeepAlive", "#/keepalive");
    expect(box!.textContent).toContain("as much data as a visible stream");
    await act(async () => push("KeepAlive", null, { holdIsSmall: true }));
    await tick();
    expect(box!.textContent).toContain("hardly any data");
  });
});

describe("Turn It Off, chosen in the Mac app's own question", () => {
  it("accepts only the answer for the session still on", async () => {
    await show("Streaming", "#/streaming");
    const { nova } = await import("@/lib/nova/useNova");
    const old = nova.sessionId;
    await change("Cooldown");
    await change("Streaming");
    expect(nova.sessionId).not.toBe(old);
    const answer = (id?: string) => act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: `stop-now:${id}` }));
    });
    await answer(old);
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(0);
    await answer(nova.sessionId);
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(1);
  });

  it.each([
    ["stop-now", 1],
    ["stop", 0], // the menu item: the page asks first
  ])("%s", async (detail, stops) => {
    await show("Streaming", "#/streaming");
    await act(async () => void window.dispatchEvent(new CustomEvent("nova-native-command", { detail })));
    await tick();
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(stops);
  });
});

describe("a start that waits for the last session to end", () => {
  it("cancels the waiting start when the owner chooses Turn It Off", async () => {
    await show("Cooldown", "#/launch", null, { startWaits: true });
    const { nova } = await import("@/lib/nova/useNova");
    expect(nova.sessionId).toBeTruthy();
    expect(nova.state.snapshot.startWaits).toBe(true);
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: `stop-now:${nova.sessionId}` }));
    });
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(1);
  });

  it("cancels a start waiting in line when the Mac app's Cancel Start comes back", async () => {
    await show("Starting", "#/launch", null, { queuePosition: 3 });
    const { nova } = await import("@/lib/nova/useNova");
    expect(nova.sessionId).toBeTruthy();
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: `stop-now:${nova.sessionId}` }));
    });
    await tick();
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(1);
    expect(document.querySelector("dialog")).toBeNull();
  });

  it("cancels a numbered place in line while the state shows Booting too", async () => {
    await show("Booting", "#/launch", null, { queuePosition: 3 });
    const { nova } = await import("@/lib/nova/useNova");
    expect(nova.sessionId).toBeTruthy();
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: `stop-now:${nova.sessionId}` }));
    });
    await tick();
    expect(bridge.invoked(BridgeMethods.sessionStop)).toHaveLength(1);
    expect(document.querySelector("dialog")).toBeNull();
  });

  it("is shown as a start, also when this page did not ask for it", async () => {
    await show("Idle", "#/");
    await act(async () => push("Cooldown", null, { startWaits: true }));
    await tick();
    expect(here()).toBe("#/launch");
    await change("Cooldown");
    expect(here()).toBe("#/cooldown");
  });
});

describe("Start over", () => {
  it("starts again also when the stuck PC is gone at once, and only one time", async () => {
    await show("Booting", "#/launch");
    await act(async () => void (await actions.requestStartOver()));
    await change("Idle");
    await tick(150);
    expect(starts()).toBe(1);
    expect(here()).toBe("#/launch");

    await change("Idle");
    expect(here()).toBe("#/");
    await open("#/launch");
    expect(here()).toBe("#/");
    expect(starts()).toBe(1);
  });
});

describe("Try again", () => {
  it("starts one PC, also with a double click", async () => {
    await show("Error", "#/errors/vmissue", "vmissue");
    await act(async () => button("Try again")!.click());
    expect(button("Try again")!.disabled).toBe(true);
    expect(here()).toBe("#/errors/vmissue");
    await act(async () => button("Try again")!.click());
    expect(bridge.invoked(BridgeMethods.sessionDismissError)).toHaveLength(1);
    await change("Idle");
    await tick(150);
    expect(starts()).toBe(1);
    expect(here()).toBe("#/launch");
  });
});
