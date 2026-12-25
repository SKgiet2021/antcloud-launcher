import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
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
  vi.stubGlobal(
    "fetch",
    vi.fn(() =>
      Promise.resolve({ ok: true, text: () => Promise.resolve("# Legal document") }),
    ),
  );
});

afterEach(() => {
  vi.unstubAllGlobals();
  if (root && container) act(() => root?.unmount());
  container?.remove();
  container = null;
  root = null;
  document.body.innerHTML = "";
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
    await tick(160);
  });
}

async function waitForHash(expected: string) {
  for (let i = 0; i < 100; i += 1) {
    if (window.location.hash === expected) return;
    await act(async () => {
      await tick(20);
    });
  }
  throw new Error(`Timed out waiting for ${expected}, at ${window.location.hash}`);
}

describe("signed out routes", () => {
  it("sends a signed-out deep link to /login", async () => {
    pushSnap("LoggedOut");
    await renderAt("#/");
    await waitForHash("#/login");
    expect(window.location.hash).toBe("#/login");
  });

  it("keeps /legal signed out, shows Back to sign in instead of the menu, and Esc returns to /login", async () => {
    pushSnap("LoggedOut");
    await renderAt("#/legal");
    expect(window.location.hash).toBe("#/legal");
    const nav = document.querySelector('nav[aria-label="Main menu"]');
    expect(nav?.textContent).toContain("Back to sign in");
    expect(nav?.textContent).not.toContain("History");
    expect(nav?.textContent).not.toContain("Settings");

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
      await tick();
    });
    await waitForHash("#/login");
    expect(window.location.hash).toBe("#/login");
  });

  it("opens the Privacy tab from /legal?section=privacy", async () => {
    pushSnap("Idle");
    await renderAt("#/legal?section=privacy");
    const active = [...document.querySelectorAll(".legal-tabs button[data-on]")].map((b) =>
      b.textContent?.trim(),
    );
    expect(active).toEqual(["Privacy"]);
  });
});
