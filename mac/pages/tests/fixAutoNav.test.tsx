import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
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

beforeAll(async () => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
});

beforeEach(() => {
  bridge.invokes = [];
});

afterEach(() => {
  if (root && container) act(() => root?.unmount());
  container?.remove();
  container = null;
  root = null;
});

function pushSnap(state: string) {
  bridge.emit("session.snapshotChanged", {
    state,
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    updatedAt: new Date(++timestamp).toISOString(),
  });
}

async function renderAt(hash: string) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    window.location.hash = hash;
    root!.render(<NovaApp />);
    await tick();
  });
  await act(async () => {
    await tick(140);
  });
}

describe("waiting for a PC keeps the page the user opened", () => {
  it("does not navigate away when the start moves from Starting to Booting", async () => {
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
    pushSnap("Starting");
    await renderAt("#/launch");
    await act(async () => {
      window.location.hash = "#/settings";
      await tick(80);
    });
    expect(window.location.hash).toBe("#/settings");

    await act(async () => {
      pushSnap("Booting");
      await tick(80);
    });
    expect(window.location.hash).toBe("#/settings");
  });
});
