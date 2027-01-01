import { afterEach, describe, expect, it } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { SecondDisplayPilot, type SecondDisplayStatus } from "@/components/nova/SecondDisplayPilot";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import { MockSessionController } from "@/lib/nova/mockController";
import { FakeBridge } from "./fakeBridge";

let root: Root;
let box: HTMLDivElement;

async function show(bridge: FakeBridge, node: ReactNode = <SecondDisplayPilot />) {
  (window as unknown as { nova?: unknown }).nova = bridge;
  box = document.body.appendChild(document.createElement("div"));
  root = createRoot(box);
  await act(async () => root.render(node));
}
const click = () => act(async () => box.querySelector("button")!.click());

async function press(label: string) {
  const button = Array.from(box.querySelectorAll("button")).find(
    (b) => b.textContent?.trim() === label,
  );
  if (!button) throw new Error(`No button: ${label}`);
  await act(async () => button.click());
}

const emit = (bridge: FakeBridge, status: SecondDisplayStatus) =>
  act(async () => {
    bridge.emit(BridgeEvents.secondDisplayChanged, status);
  });

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

const withStatus = (bridge: FakeBridge, status: SecondDisplayStatus) =>
  bridge.responses.set(BridgeMethods.secondDisplayStatus, status);

afterEach(() => {
  act(() => root.unmount());
  box.remove();
  delete (window as unknown as { nova?: unknown }).nova;
});

describe("second display without a state field (Windows today)", () => {
  it("says in words why it did not open", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.secondDisplayStatus, { running: false });
    bridge.failures.set(BridgeMethods.secondDisplayStart, new Error("unknown"));
    await show(bridge);
    await click();
    expect(box.textContent).toBe("Add second displayTry again.");
  });

  it("still offers to remove a display that could not be removed", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.secondDisplayStatus, { running: true });
    bridge.failures.set(BridgeMethods.secondDisplayStop, new Error("offline"));
    await show(bridge);
    await click();
    expect(box.querySelector("button")!.textContent).toBe("Remove second display");
    expect(box.textContent).toMatch(/Wi-Fi/);
  });

  it("starts and stops as before", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false });
    bridge.responses.set(BridgeMethods.secondDisplayStart, {
      running: true,
      address: "127.0.0.1",
    });
    bridge.responses.set(BridgeMethods.secondDisplayStop, { running: false });
    await show(bridge);
    await press("Add second display");
    expect(box.querySelector("button")!.textContent).toBe("Remove second display");
    expect(box.textContent).toContain("move the pointer between the two");
    await press("Remove second display");
    expect(box.querySelector("button")!.textContent).toBe("Add second display");
    expect(bridge.invoked(BridgeMethods.secondDisplayStart)).toHaveLength(1);
    expect(bridge.invoked(BridgeMethods.secondDisplayStop)).toHaveLength(1);
  });
});

describe("second display on the Mac and new hosts", () => {
  it("idle: Add second display starts it", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle", reason: null, pin: null });
    await show(bridge);
    expect(box.textContent).toBe("Add second display");
    bridge.responses.set(BridgeMethods.secondDisplayStart, {
      running: false,
      state: "starting",
      reason: null,
      pin: null,
    });
    await press("Add second display");
    expect(bridge.invoked(BridgeMethods.secondDisplayStart)).toHaveLength(1);
    expect(box.textContent).toContain("Opening…");
  });

  it("starting: Opening… with Cancel, which stops it", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "starting", reason: null, pin: null });
    await show(bridge);
    const opening = Array.from(box.querySelectorAll("button")).find(
      (b) => b.textContent === "Opening…",
    )!;
    expect(opening.disabled).toBe(true);
    expect(box.textContent).toContain("Opening…");
    expect(box.textContent).toContain("Cancel");
    bridge.responses.set(BridgeMethods.secondDisplayStop, {
      running: false,
      state: "stopping",
      reason: null,
      pin: null,
    });
    await press("Cancel");
    expect(bridge.invoked(BridgeMethods.secondDisplayStop)).toHaveLength(1);
  });

  it("running: Remove second display and the line about moving the pointer", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: true, state: "running", reason: null, pin: null });
    bridge.responses.set(BridgeMethods.secondDisplayStop, {
      running: false,
      state: "stopping",
      reason: null,
      pin: null,
    });
    await show(bridge);
    expect(box.textContent).toContain("Remove second display");
    expect(box.textContent).toContain("move the pointer between the two");
    await press("Remove second display");
    expect(bridge.invoked(BridgeMethods.secondDisplayStop)).toHaveLength(1);
  });

  it("stopping: Closing…", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "stopping", reason: null, pin: null });
    await show(bridge);
    const closing = box.querySelector("button")!;
    expect(closing.textContent).toBe("Closing…");
    expect(closing.disabled).toBe(true);
    expect(box.querySelectorAll("button")).toHaveLength(1);
  });

  it.each([
    ["pcOff", "Start your PC first."],
    ["linkOff", "The private link isn't connected yet."],
    ["noServer", "The second display isn't set up on your PC yet."],
    ["noPicture", "Your PC needs its display driver first."],
  ])("notReady (%s) says why and offers Try again", async (reason, text) => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "notReady", reason, pin: null });
    await show(bridge);
    expect(box.textContent).toContain(text);
    bridge.responses.set(BridgeMethods.secondDisplayStart, {
      running: false,
      state: "starting",
      reason: null,
      pin: null,
    });
    await press("Try again");
    expect(bridge.invoked(BridgeMethods.secondDisplayStart)).toHaveLength(1);
  });

  it("notReady shows the error sentence instead when the host gives one", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, {
      running: false,
      state: "notReady",
      reason: "noServer",
      error: "The second display needs a quick update on your PC.",
      pin: null,
    });
    await show(bridge);
    expect(box.textContent).toContain("The second display needs a quick update on your PC.");
    expect(box.textContent).not.toContain("isn't set up on your PC yet");
    expect(box.textContent).toContain("Try again");
  });

  it("needsPairing: asks to connect once and Connect pairs", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "needsPairing", reason: null, pin: null });
    await show(bridge);
    expect(box.textContent).toContain("Connect the second display once.");
    bridge.responses.set(BridgeMethods.secondDisplayPair, {
      running: false,
      state: "pairing",
      reason: null,
      pin: "2468",
    });
    await press("Connect");
    expect(bridge.invoked(BridgeMethods.secondDisplayPair)).toHaveLength(1);
  });

  it("pairing: shows the PIN as four digits and the three steps", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "needsPairing", reason: null, pin: null });
    await show(bridge);
    await emit(bridge, { running: false, state: "pairing", reason: null, pin: "0427" });

    const pinBlock = box.querySelector(".sd-pin")!;
    expect(pinBlock.getAttribute("aria-label")).toBe("Your PIN: 0 4 2 7");
    const digits = Array.from(box.querySelectorAll(".sd-pin-digit"));
    expect(digits.map((d) => d.textContent)).toEqual(["0", "4", "2", "7"]);
    expect(digits.every((d) => d.getAttribute("aria-hidden") === "true")).toBe(true);

    expect(box.textContent).toContain(
      "On your PC, open https://localhost:48990 in the browser.",
    );
    expect(box.textContent).toContain("Sign in there, and choose PIN.");
    expect(box.textContent).toContain("Type this number.");
    expect(box.textContent).toContain("Waiting for your PC…");
    expect(box.textContent).toContain("Cancel");
    expect(box.querySelector(".sd-cert")!.textContent).toMatch(/safety warning/i);
  });

  it("pairing: the PIN goes away as soon as the state changes, and focus returns to the button", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "needsPairing", reason: null, pin: null });
    await show(bridge);
    await emit(bridge, { running: false, state: "pairing", reason: null, pin: "0427" });
    expect(document.activeElement).toBe(box.querySelector(".sd-pin"));
    expect(box.textContent).toContain("Waiting for your PC…");

    await emit(bridge, { running: true, state: "running", reason: null, pin: null });
    expect(box.querySelector(".sd-pin")).toBeNull();
    expect(box.textContent).not.toContain("Waiting for your PC…");
    const button = box.querySelector("button")!;
    expect(button.textContent).toBe("Remove second display");
    expect(document.activeElement).toBe(button);
  });

  it("pairing: keeps the PIN hidden when the status moves on but still carries a pin", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "pairing", reason: null, pin: "0427" });
    await show(bridge);
    expect(box.querySelector(".sd-pin")).not.toBeNull();
    await emit(bridge, { running: false, state: "idle", reason: null, pin: "0427" });
    expect(box.querySelector(".sd-pin")).toBeNull();
    expect(box.textContent).not.toContain("0427");
  });

  it("pairing: Cancel stops and focus returns to the button", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "pairing", reason: null, pin: "0427" });
    bridge.responses.set(BridgeMethods.secondDisplayStop, {
      running: false,
      state: "stopping",
      reason: null,
      pin: null,
    });
    await show(bridge);
    await emit(bridge, { running: false, state: "pairing", reason: null, pin: "0427" });
    expect(document.activeElement).toBe(box.querySelector(".sd-pin"));
    await press("Cancel");
    expect(bridge.invoked(BridgeMethods.secondDisplayStop)).toHaveLength(1);
    await emit(bridge, { running: false, state: "stopping", reason: null, pin: null });
    await emit(bridge, { running: false, state: "idle", reason: null, pin: null });
    const button = box.querySelector("button")!;
    expect(button.textContent).toBe("Add second display");
    expect(document.activeElement).toBe(button);
  });

  it("pairing flow: Connect, PIN appears, focus on PIN, then running", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "needsPairing", reason: null, pin: null });
    let pairAnswer = deferred<SecondDisplayStatus>();
    const original = bridge.invoke.bind(bridge);
    let calls = 0;
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === BridgeMethods.secondDisplayPair) {
        calls += 1;
        return pairAnswer.promise;
      }
      return original(method, payload);
    }) as typeof bridge.invoke;
    await show(bridge);
    await press("Connect");
    expect(calls).toBe(1);
    await act(async () => {
      pairAnswer.resolve({ running: false, state: "pairing", reason: null, pin: "1234" });
      await Promise.resolve();
    });
    expect(box.querySelectorAll(".sd-pin-digit")).toHaveLength(4);
    expect(document.activeElement).toBe(box.querySelector(".sd-pin"));
  });

  it("one request at a time: a second press while waiting does nothing", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle", reason: null, pin: null });
    const pending = deferred<SecondDisplayStatus>();
    const original = bridge.invoke.bind(bridge);
    let calls = 0;
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === BridgeMethods.secondDisplayStart) {
        calls += 1;
        return pending.promise;
      }
      return original(method, payload);
    }) as typeof bridge.invoke;
    await show(bridge);
    const button = box.querySelector("button")!;
    await act(async () => {
      button.click();
      button.click();
    });
    expect(calls).toBe(1);
    expect(button.disabled).toBe(true);
    await act(async () => {
      pending.resolve({ running: true, state: "running", reason: null, pin: null });
      await Promise.resolve();
    });
    expect(box.textContent).toContain("Remove second display");
  });

  it("a late answer after a newer event is ignored", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle", reason: null, pin: null });
    const pending = deferred<SecondDisplayStatus>();
    const original = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === BridgeMethods.secondDisplayStart) return pending.promise;
      return original(method, payload);
    }) as typeof bridge.invoke;
    await show(bridge);
    await press("Add second display");
    await emit(bridge, { running: true, state: "running", reason: null, pin: null });
    expect(box.textContent).toContain("Remove second display");
    await act(async () => {
      pending.resolve({ running: false, state: "starting", reason: null, pin: null });
      await Promise.resolve();
    });
    expect(box.textContent).toContain("Remove second display");
    expect(box.textContent).not.toContain("Opening…");
  });

  it("a status answer that comes after a newer event is ignored", async () => {
    const bridge = new FakeBridge();
    const first = deferred<SecondDisplayStatus>();
    const original = bridge.invoke.bind(bridge);
    let firstCall = true;
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === BridgeMethods.secondDisplayStatus && firstCall) {
        firstCall = false;
        return first.promise;
      }
      return original(method, payload);
    }) as typeof bridge.invoke;
    await show(bridge);
    await emit(bridge, { running: false, state: "pairing", reason: null, pin: "5678" });
    await act(async () => {
      first.resolve({ running: false, state: "idle", reason: null, pin: null });
      await Promise.resolve();
    });
    expect(Array.from(box.querySelectorAll(".sd-pin-digit")).map((d) => d.textContent)).toEqual([
      "5",
      "6",
      "7",
      "8",
    ]);
  });

  it("a late failure after a newer event is ignored", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle", reason: null, pin: null });
    const pending = deferred<SecondDisplayStatus>();
    const original = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === BridgeMethods.secondDisplayStart) return pending.promise;
      return original(method, payload);
    }) as typeof bridge.invoke;
    await show(bridge);
    await press("Add second display");
    await emit(bridge, { running: true, state: "running", reason: null, pin: null });
    await act(async () => {
      pending.reject(new Error("offline"));
      await Promise.resolve();
    });
    expect(box.querySelector(".is-error")).toBeNull();
    expect(box.textContent).toContain("Remove second display");
  });

  it("ignores answers after unmount", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle", reason: null, pin: null });
    const pending = deferred<SecondDisplayStatus>();
    const original = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === BridgeMethods.secondDisplayStart) return pending.promise;
      return original(method, payload);
    }) as typeof bridge.invoke;
    await show(bridge);
    await press("Add second display");
    act(() => root.unmount());
    await act(async () => {
      pending.resolve({ running: true, state: "running", reason: null, pin: null });
      await Promise.resolve();
    });
    expect(box.textContent).toBe("");
    // Put a root back so afterEach can unmount cleanly.
    root = createRoot(box);
    await act(async () => root.render(<div />));
  });

  it("the mock bridge walks through idle, running, pair and stop", async () => {
    const bridge = new MockHostBridge(new MockSessionController());
    const status = () => bridge.invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayStatus);
    expect((await status()).state).toBe("idle");
    expect((await bridge.invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayStart)).state).toBe(
      "running",
    );
    expect((await bridge.invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayStop)).state).toBe(
      "idle",
    );
    const pairing = await bridge.invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayPair);
    expect(pairing.state).toBe("pairing");
    expect(pairing.pin).toMatch(/^\d{4}$/);
    expect((await bridge.invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayStop)).state).toBe(
      "idle",
    );
    bridge.dispose();
  });

  it("shows a plain sentence when a request fails and keeps the state", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle", reason: null, pin: null });
    bridge.failures.set(BridgeMethods.secondDisplayStart, new Error("offline"));
    await show(bridge);
    await press("Add second display");
    expect(box.textContent).toContain("Add second display");
    expect(box.textContent).toMatch(/Wi-Fi/);
  });
});

describe("second display, stopping what still waits", () => {
  it("cancels an opening whose answer has not come", async () => {
    const bridge = new FakeBridge();
    withStatus(bridge, { running: false, state: "idle" });
    const opening = deferred<SecondDisplayStatus>();
    const asked: string[] = [];
    const answer = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, params?: unknown) => {
      asked.push(method);
      if (method === BridgeMethods.secondDisplayStart) return opening.promise;
      if (method === BridgeMethods.secondDisplayStop)
        return Promise.resolve({ running: false, state: "idle" });
      return answer(method, params);
    }) as typeof bridge.invoke;
    await show(bridge);
    await press("Add second display");
    await emit(bridge, { running: false, state: "starting" });
    await press("Cancel");
    expect(asked).toContain(BridgeMethods.secondDisplayStop);
    await act(async () => opening.resolve({ running: true, state: "running" }));
    expect(box.textContent).toContain("Add second display");
    expect(box.querySelector("button")!.disabled).toBe(false);
  });
});
