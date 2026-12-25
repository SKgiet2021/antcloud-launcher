import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { BridgeMethods } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

class ClearErrorBridge extends FakeBridge {
  override async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    const result = await super.invoke<T>(method, payload);
    if (method === BridgeMethods.sessionDismissError) {
      this.emit("session.snapshotChanged", {
        state: "Idle",
        vmIp: null,
        queuePosition: null,
        timeLeftMinutes: null,
        error: null,
        keepAliveEnabled: false,
        updatedAt: new Date(Date.now() + 60_000).toISOString(),
      });
    }
    return result;
  }
}

let bridge: ClearErrorBridge;
let NovaApp: ComponentType;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
let timestamp = Date.now();

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

beforeAll(async () => {
  bridge = new ClearErrorBridge();
  (window as unknown as { nova: ClearErrorBridge }).nova = bridge;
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

function pushSnap(snapshot: Record<string, unknown>) {
  bridge.emit("session.snapshotChanged", {
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    ...snapshot,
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

async function waitFor(check: () => boolean) {
  for (let i = 0; i < 100; i += 1) {
    if (check()) return;
    await act(async () => {
      await tick(20);
    });
  }
  throw new Error("Timed out waiting for the start");
}

describe("starting again from Home while the last start failed", () => {
  it("clears the error, waits for Idle and starts the PC once", async () => {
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
    pushSnap({ state: "Error", error: "vmissue" });
    await renderAt("#/errors/vmissue");

    await act(async () => {
      window.location.hash = "#/";
      await tick(80);
    });
    const start = container!.querySelector<HTMLButtonElement>('button[aria-label="Start PC"]');
    expect(start).toBeTruthy();

    await act(async () => {
      start!.click();
      await tick();
    });
    await waitFor(() => bridge.invoked(BridgeMethods.sessionStart).length > 0);

    expect(bridge.invoked(BridgeMethods.sessionDismissError)).toHaveLength(1);
    expect(bridge.invoked(BridgeMethods.sessionStart)).toHaveLength(1);
  });
});
