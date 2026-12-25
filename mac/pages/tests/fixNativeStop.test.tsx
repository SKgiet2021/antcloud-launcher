import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { FakeBridge } from "./fakeBridge";

let bridge: FakeBridge;
let NovaApp: ComponentType;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
let timestamp = Date.now();

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

const dialogPrototype = (window.HTMLDialogElement ?? window.HTMLElement).prototype as {
  showModal?: () => void;
  close?: () => void;
};
const originalShowModal = Object.getOwnPropertyDescriptor(dialogPrototype, "showModal");
const originalClose = Object.getOwnPropertyDescriptor(dialogPrototype, "close");

beforeAll(async () => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
});

beforeEach(() => {
  bridge.invokes = [];
  Object.defineProperty(dialogPrototype, "showModal", {
    configurable: true,
    writable: true,
    value: function (this: HTMLElement) {
      this.setAttribute("open", "");
    },
  });
  Object.defineProperty(dialogPrototype, "close", {
    configurable: true,
    writable: true,
    value: function (this: HTMLElement) {
      this.removeAttribute("open");
    },
  });
});

afterEach(() => {
  if (root && container) act(() => root?.unmount());
  container?.remove();
  container = null;
  root = null;
  document.querySelector("dialog")?.remove();
  if (originalShowModal) Object.defineProperty(dialogPrototype, "showModal", originalShowModal);
  else delete dialogPrototype.showModal;
  if (originalClose) Object.defineProperty(dialogPrototype, "close", originalClose);
  else delete dialogPrototype.close;
});

afterAll(() => {
  delete (window as unknown as { nova?: unknown }).nova;
});

function pushSnap(snapshot: Record<string, unknown>) {
  bridge.emit("session.snapshotChanged", {
    vmIp: "10.0.0.5",
    queuePosition: null,
    timeLeftMinutes: 100,
    error: null,
    keepAliveEnabled: false,
    ...snapshot,
    updatedAt: new Date(++timestamp).toISOString(),
  });
}

async function renderStreaming() {
  bridge.emit("session.planChanged", {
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
  });
  pushSnap({ state: "Streaming" });
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    window.location.hash = "#/streaming";
    root!.render(<NovaApp />);
    await tick();
  });
  await act(async () => {
    await tick(140);
  });
}

describe("command-shift-x cannot stop the PC with one press", () => {
  it("asks before the menu stop command even when ask-before-stopping is off", async () => {
    await renderStreaming();
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "stop" }));
      await tick();
    });
    const dialog = document.querySelector("dialog");
    expect(dialog, "stop confirmation dialog").toBeTruthy();
    expect(dialog?.textContent).toContain("Stop your PC now?");
    expect(bridge.invoked("session.stop")).toHaveLength(0);

    await act(async () => {
      dialog!.querySelector<HTMLButtonElement>('[data-action="confirm"]')!.click();
      await tick();
    });
    expect(bridge.invoked("session.stop")).toHaveLength(1);
  });

  it("prevents the default for a repeated stop shortcut", async () => {
    await renderStreaming();
    const event = new KeyboardEvent("keydown", {
      key: "x",
      ctrlKey: true,
      shiftKey: true,
      repeat: true,
      bubbles: true,
      cancelable: true,
    });
    await act(async () => {
      window.dispatchEvent(event);
      await tick();
    });
    expect(event.defaultPrevented).toBe(true);
  });
});
