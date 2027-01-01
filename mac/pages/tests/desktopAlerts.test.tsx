import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    connect: vi.fn(),
    setSettings: vi.fn(),
    stop: vi.fn(),
    disconnect: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => mocks.state,
    nova: mocks.nova,
    toast: mocks.toast,
  };
});

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { DesktopAlertsSettings } from "@/components/nova/screens/DesktopAlertsSettings";
import {
  DESKTOP_ALERTS_STORAGE_KEY,
  desktopAlertKindsBetween,
  type DesktopAlertSignals,
} from "@/components/nova/desktopAlerts";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

function preferences(enabled: boolean, events: Partial<Record<"ready" | "low" | "lost" | "done", boolean>> = {}) {
  return {
    enabled,
    events: { ready: true, low: true, lost: true, done: true, ...events },
  };
}

function enableAlerts(events: Partial<Record<"ready" | "low" | "lost" | "done", boolean>> = {}) {
  localStorage.setItem(DESKTOP_ALERTS_STORAGE_KEY, JSON.stringify(preferences(true, events)));
}

function setLayerState(input: {
  state?: string;
  left?: number | null;
  recording?: Record<string, unknown> | null;
  hydrated?: boolean;
  demo?: boolean;
  reconnectOffered?: boolean;
}) {
  const current = mocks.state;
  const recording =
    input.recording === undefined
      ? current.recording
      : input.recording === null
        ? null
        : { ...input.recording };
  mocks.state = {
    ...current,
    hydrated: input.hydrated ?? current.hydrated,
    demo: input.demo ?? current.demo,
    // As in the app: the plan stands still during a session, `remaining` counts down.
    plan: input.left === undefined ? current.plan : input.left == null ? null : { leftMinutes: 100 },
    remaining: input.left ?? current.remaining,
    snapshot: {
      ...current.snapshot,
      state: input.state ?? current.snapshot.state,
      reconnectOffered: input.reconnectOffered ?? current.snapshot.reconnectOffered ?? false,
    },
    recording,
  };
}

async function cleanupRender() {
  if (root) {
    await act(async () => {
      root?.unmount();
    });
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
}

async function render(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(node);
    await tick();
  });
  return container;
}

async function rerenderLayer() {
  await act(async () => {
    root!.render(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    );
    await tick();
  });
}

async function renderLayer() {
  await render(
    <MemoryRouter>
      <GlobalLayer />
    </MemoryRouter>,
  );
}

function installBridge(result: unknown = { ok: true }) {
  const invoke = vi.fn().mockResolvedValue(result);
  Object.defineProperty(window, "nova", {
    configurable: true,
    writable: true,
    value: { invoke },
  });
  return invoke;
}

function removeBridge() {
  Object.defineProperty(window, "nova", {
    configurable: true,
    writable: true,
    value: undefined,
  });
}

function switchByLabel(label: string): HTMLButtonElement {
  const button = document.querySelector(`button[role="switch"][aria-label="${label}"]`);
  expect(button, `switch "${label}"`).toBeTruthy();
  return button as HTMLButtonElement;
}

async function click(element: HTMLElement) {
  await act(async () => {
    element.click();
    await tick();
  });
}

function testButton(): HTMLButtonElement {
  const button = [...document.querySelectorAll("button")].find((candidate) =>
    candidate.textContent?.trim() === "Send a test alert",
  );
  expect(button, "test notification button").toBeTruthy();
  return button as HTMLButtonElement;
}

beforeEach(() => {
  localStorage.clear();
  removeBridge();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  mocks.state = {
    hydrated: true,
    demo: false,
    snapshot: { state: "Idle", reconnectOffered: false },
    plan: { leftMinutes: 100 },
    remaining: 100,
    recording: null,
    settings: { showPerformanceOverlay: false, captureSystemKeys: "Never" },
  };
});

afterEach(async () => {
  await cleanupRender();
});

describe("desktop notification trigger logic", () => {
  it("stays silent by default and suppresses first hydration and rerenders", async () => {
    const invoke = installBridge();
    setLayerState({ hydrated: true, state: "Ready", left: 5, recording: { state: "Idle", filePath: "old.webm" } });
    await renderLayer();
    await rerenderLayer();
    await rerenderLayer();

    setLayerState({ hydrated: false, state: "Booting", left: 50, recording: null });
    await rerenderLayer();
    setLayerState({ hydrated: true, state: "Ready", left: 50, recording: null });
    await rerenderLayer();

    expect(invoke).not.toHaveBeenCalled();
  });

  it("sends once per real ready, low, and lost edge", async () => {
    enableAlerts();
    const invoke = installBridge();
    setLayerState({ state: "Booting", left: 50, recording: null });
    await renderLayer();

    setLayerState({ state: "Ready" });
    await rerenderLayer();
    setLayerState({ left: 10 });
    await rerenderLayer();
    await rerenderLayer();

    setLayerState({ state: "Streaming" });
    await rerenderLayer();
    setLayerState({ state: "Error" });
    await rerenderLayer();
    await rerenderLayer();

    expect(invoke.mock.calls).toEqual([
      ["desktop.notify", { kind: "ready" }],
      ["desktop.notify", { kind: "low" }],
      ["desktop.notify", { kind: "lost" }],
    ]);
  });

  it("calls a stream lost only when it was not the user who ended it", () => {
    const at = (state: string, streamFailure: string | null = null) =>
      ({
        state,
        streamFailure,
        leftMinutes: 50,
        recordingState: null,
        recordingFilePath: null,
        recordingError: null,
      }) as DesktopAlertSignals;
    // Dropped while the PC stays on, or the PC went off by itself.
    expect(desktopAlertKindsBetween(at("Streaming"), at("KeepAlive", "lost"))).toEqual(["lost"]);
    expect(desktopAlertKindsBetween(at("KeepAlive"), at("KeepAlive", "lost"))).toEqual(["lost"]);
    expect(desktopAlertKindsBetween(at("Streaming"), at("Idle"))).toEqual(["lost"]);
    expect(desktopAlertKindsBetween(at("KeepAlive"), at("Idle"))).toEqual(["lost"]);
    expect(desktopAlertKindsBetween(at("KeepAlive"), at("Error"))).toEqual(["lost"]);
    // Already announced when the stream dropped, so the end is not news again.
    expect(desktopAlertKindsBetween(at("KeepAlive", "lost"), at("Idle"))).toEqual([]);
    expect(desktopAlertKindsBetween(at("KeepAlive", "lost"), at("Error"))).toEqual([]);
    // Hidden, stopped, still held after a drop, or the wait line cancelled.
    expect(desktopAlertKindsBetween(at("Streaming"), at("KeepAlive"))).toEqual([]);
    expect(desktopAlertKindsBetween(at("Streaming"), at("Cooldown"))).toEqual([]);
    expect(desktopAlertKindsBetween(at("KeepAlive", "lost"), at("KeepAlive", "lost"))).toEqual([]);
    expect(desktopAlertKindsBetween(at("Starting"), at("Idle"))).toEqual([]);
  });

  it("tells someone who waits in another app that the start failed", async () => {
    const at = (state: string) => ({ state, leftMinutes: 50 }) as DesktopAlertSignals;
    expect(desktopAlertKindsBetween(at("Booting"), at("Error"))).toEqual(["failed"]);
    expect(desktopAlertKindsBetween(at("Starting"), at("Error"))).toEqual(["failed"]);
    expect(desktopAlertKindsBetween(at("Booting"), at("Idle"))).toEqual(["failed"]);
    expect(desktopAlertKindsBetween(at("Booting"), at("Cooldown"))).toEqual([]);

    // The same switch as "PC ready".
    enableAlerts({ ready: false });
    const invoke = installBridge();
    setLayerState({ state: "Booting", left: 50, recording: null });
    await renderLayer();
    setLayerState({ state: "Error" });
    await rerenderLayer();
    expect(invoke).not.toHaveBeenCalled();

    enableAlerts();
    setLayerState({ state: "Booting" });
    await rerenderLayer();
    setLayerState({ state: "Error" });
    await rerenderLayer();
    expect(invoke.mock.calls).toEqual([["desktop.notify", { kind: "failed" }]]);
  });

  it("honors per-event preferences", async () => {
    enableAlerts({ ready: false, low: true });
    const invoke = installBridge();
    setLayerState({ state: "Booting", left: 50, recording: null });
    await renderLayer();

    setLayerState({ state: "Ready" });
    await rerenderLayer();
    setLayerState({ left: 9 });
    await rerenderLayer();

    expect(invoke.mock.calls).toEqual([["desktop.notify", { kind: "low" }]]);
  });

  it("does not send lost on intentional disconnects or keep-alive", async () => {
    enableAlerts();
    const invoke = installBridge();
    setLayerState({ state: "Streaming", recording: null });
    await renderLayer();

    setLayerState({ state: "KeepAlive" });
    await rerenderLayer();
    setLayerState({ state: "Streaming" });
    await rerenderLayer();
    setLayerState({ state: "Cooldown" });
    await rerenderLayer();

    expect(invoke).not.toHaveBeenCalled();
  });

  it("sends done only for a saved recording and never for errors or missing output", async () => {
    enableAlerts();
    const invoke = installBridge();
    setLayerState({ state: "Streaming", recording: { state: "Recording", filePath: null, error: null } });
    await renderLayer();

    setLayerState({ recording: { state: "Error", filePath: null, error: "encoder failed" } });
    await rerenderLayer();
    setLayerState({ recording: { state: "Recording", filePath: null, error: null } });
    await rerenderLayer();
    setLayerState({ recording: { state: "Finalizing", filePath: null, error: null } });
    await rerenderLayer();
    setLayerState({ recording: { state: "Idle", filePath: null, error: null } });
    await rerenderLayer();

    setLayerState({ recording: { state: "Recording", filePath: null, error: null } });
    await rerenderLayer();
    setLayerState({ recording: { state: "Finalizing", filePath: "private-folder\\take.webm", error: null } });
    await rerenderLayer();
    setLayerState({ recording: { state: "Idle", filePath: "private-folder\\take.webm", error: null } });
    await rerenderLayer();
    await rerenderLayer();

    expect(invoke.mock.calls).toEqual([["desktop.notify", { kind: "done" }]]);
    expect(JSON.stringify(invoke.mock.calls)).not.toContain("private-folder");
  });

  it("reports an honest failure when the host rejects a notification", async () => {
    enableAlerts();
    const invoke = installBridge({ ok: false });
    setLayerState({ state: "Booting", recording: null });
    await renderLayer();

    setLayerState({ state: "Ready" });
    await rerenderLayer();

    expect(invoke).toHaveBeenCalledTimes(1);
    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Windows alert not shown",
      expect.stringContaining("Windows settings"),
    );
  });
});

describe("DesktopAlertsSettings", () => {
  it("defaults off, persists local per-event choices, and sends an explicit test", async () => {
    const invoke = installBridge({ ok: true });
    await render(<DesktopAlertsSettings />);

    expect(switchByLabel("Show Windows alerts").getAttribute("aria-checked")).toBe("false");
    expect(switchByLabel("Plan low alert").getAttribute("aria-checked")).toBe("true");

    await click(switchByLabel("Show Windows alerts"));
    await click(switchByLabel("Plan low alert"));

    expect(JSON.parse(localStorage.getItem(DESKTOP_ALERTS_STORAGE_KEY) ?? "{}")).toEqual(
      preferences(true, { low: false }),
    );

    await click(testButton());
    expect(invoke).toHaveBeenCalledWith("desktop.notify", { kind: "test" });
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Test alert sent",
      expect.stringMatching(/If you didn't see it.*Focus Assist/),
    );
  });

  it("shows inline and toast feedback when the host rejects the test", async () => {
    installBridge({ ok: false });
    await render(<DesktopAlertsSettings />);

    await click(testButton());

    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Test alert not sent",
      expect.stringContaining("Windows did not accept it"),
    );
    expect(document.body.textContent).toContain("Not sent. Windows did not accept it.");
  });

  it("handles a missing bridge honestly without attempting an invoke", async () => {
    await render(<DesktopAlertsSettings />);

    expect(document.body.textContent).toContain("Only the desktop app can do this.");
    expect(testButton().disabled).toBe(true);
    expect(switchByLabel("Show Windows alerts").disabled).toBe(true);
  });

  it("never sends in demo mode even if a bridge object exists", async () => {
    mocks.state.demo = true;
    const invoke = installBridge();
    await render(<DesktopAlertsSettings />);

    expect(document.body.textContent).toContain("The demo never shows Windows alerts.");
    expect(testButton().disabled).toBe(true);
    expect(switchByLabel("Show Windows alerts").disabled).toBe(true);
    await click(testButton());
    expect(invoke).not.toHaveBeenCalled();
  });

  it("falls back to safe defaults for malformed local preferences", async () => {
    localStorage.setItem(DESKTOP_ALERTS_STORAGE_KEY, "{not-json");
    installBridge();
    await render(<DesktopAlertsSettings />);

    expect(switchByLabel("Show Windows alerts").getAttribute("aria-checked")).toBe("false");
    expect(switchByLabel("PC ready alert").getAttribute("aria-checked")).toBe("true");
  });
});