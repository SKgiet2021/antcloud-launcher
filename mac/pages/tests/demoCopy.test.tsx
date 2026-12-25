import { beforeAll, afterEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { FakeBridge } from "./fakeBridge";

/* ————————————————————————————————————————————————————————————————————————————
   With window.nova present (production host mode), the UI shows REAL copy:
   no demo credentials, no demo build notes, no fake hints.
   ———————————————————————————————————————————————————————————————————————————— */

let bridge: FakeBridge;
let NovaApp: ComponentType;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

beforeAll(async () => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
});

afterEach(() => {
  if (root && container) act(() => root?.unmount());
  container?.remove();
  container = null;
  root = null;
});

const tick = (ms = 60) => new Promise((r) => setTimeout(r, ms));

async function renderAt(hash: string): Promise<string> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    window.location.hash = hash;
    root!.render(<NovaApp />);
    await tick();
  });
  // second flush so lazy screens (LoginScreen rides its own chunk) resolve
  await act(async () => {
    await tick(140);
  });
  return container.textContent ?? "";
}

async function clickTab(label: string): Promise<void> {
  await act(async () => {
    const btn = [...document.querySelectorAll("button")].find((b) => b.textContent?.trim() === label);
    btn?.click();
    await tick();
  });
}

describe("production copy with window.nova present", () => {
  it("the login screen shows no demo strings or pre-filled credentials", async () => {
    bridge.emit("session.snapshotChanged", {
      state: "LoggedOut",
      vmIp: null,
      queuePosition: null,
      timeLeftMinutes: null,
      error: null,
      keepAliveEnabled: false,
      updatedAt: "2025-01-01T10:00:00Z",
    });
    const text = await renderAt("#/login");
    expect(text).not.toContain("Demo build");
    expect(text).not.toContain("000000");
    expect(text).not.toContain("4-character");
    const email = document.getElementById("au-email-in") as HTMLInputElement | null;
    expect(email?.value ?? "").toBe("");
  });

  it("the help pane does not claim the demo build", async () => {
    bridge.emit("session.snapshotChanged", {
      state: "Idle",
      vmIp: null,
      queuePosition: null,
      timeLeftMinutes: null,
      error: null,
      keepAliveEnabled: false,
      updatedAt: "2025-01-01T10:00:00Z",
    });
    bridge.emit("session.planChanged", {
      planName: "Supultimate",
      subscriptionStatus: "active",
      renewDate: "2025-02-01T00:00:00Z",
      totalMinutes: 2400,
      usedMinutes: 100,
      leftMinutes: 2300,
      daysLeft: 30,
      isNightPlan: false,
      isBasic: false,
      isPaid: true,
    });
    const text = await renderAt("#/settings");
    expect(text).not.toContain("mock session controller");
    await clickTab("Help and logs");
    expect(document.body.textContent ?? "").toContain("Stream window file");
    expect(document.body.textContent ?? "").not.toContain("Sample data");
  });
});
