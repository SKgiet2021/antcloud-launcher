import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import type { PlanSnapshot, SessionRecord } from "@/lib/nova/types";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    setSettings: vi.fn(),
    applyPreset: vi.fn(),
    checkUpdate: vi.fn(),
    openUpdate: vi.fn(),
    downloadUpdate: vi.fn(),
    runUpdate: vi.fn(),
    exportDiagnostics: vi.fn(),
    logout: vi.fn(),
    connect: vi.fn(),
    stop: vi.fn(),
    disconnect: vi.fn(),
    start: vi.fn(),
    openPlans: vi.fn(),
    openSupport: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { LogsScreen } from "@/components/nova/screens/LogsScreen";
import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
const clipboardWrite = vi.fn();

const tick = (ms = 40) => new Promise((resolve) => setTimeout(resolve, ms));

const PLAN: PlanSnapshot = {
  accountName: "Ada",
  accountLastName: "Lovelace",
  accountEmail: "ada@example.test",
  accountLocation: "London",
  emailVerified: true,
  accountInactive: false,
  vmId: 7,
  planName: "Supultimate",
  subscriptionStatus: "active",
  renewDate: "2026-12-28T09:00:00Z",
  totalMinutes: 2400,
  usedMinutes: 555,
  leftMinutes: 1287,
  daysLeft: 6,
  isNightPlan: false,
  isBasic: false,
  isPaid: true,
};

function resetState(overrides: Partial<NovaState> = {}) {
  mocks.state = {
    ...baseState,
    demo: false,
    hydrated: true,
    plan: { ...PLAN },
    settings: { ...baseState.settings, clipboardSync: false, reduceMotion: false },
    snapshot: { ...baseState.snapshot, state: "Streaming" },
    flags: { ...baseState.flags, updateAvailable: false },
    client: {
      ...baseState.client,
      version: "1.4.2",
      latestVersion: "2.0.0",
      updating: false,
      updateProgress: null,
    },
    recent: [],
    archive: [],
    logs: [],
    diagLogs: [],
    now: new Date("2026-12-22T12:00:00Z"),
    ...overrides,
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

async function rerender(node: ReactNode) {
  await act(async () => {
    root!.render(node);
    await tick();
  });
}

async function clickButton(label: string) {
  const button = [...document.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );
  expect(button, `button "${label}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
  return button as HTMLButtonElement;
}

async function clickButtonInGroup(ariaLabel: string, label: string) {
  const group = document.querySelector(`[role="radiogroup"][aria-label="${ariaLabel}"]`);
  expect(group, `radiogroup "${ariaLabel}"`).toBeTruthy();
  const button = [...group!.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );
  expect(button, `button "${label}" in "${ariaLabel}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
}

async function clickButtonInRow(rowTitle: string, buttonLabel: string) {
  const row = [...document.querySelectorAll(".set-row")].find(
    (candidate) => candidate.querySelector("b")?.textContent?.trim() === rowTitle,
  );
  expect(row, `row "${rowTitle}"`).toBeTruthy();
  const button = [...row!.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === buttonLabel,
  );
  expect(button, `button "${buttonLabel}" in row "${rowTitle}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
}

async function changeNumberInput(input: HTMLInputElement, value: string) {
  await act(async () => {
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
    setter?.call(input, value);
    input.dispatchEvent(new Event("input", { bubbles: true }));
    await tick(10);
  });
  await act(async () => {
    input.dispatchEvent(new FocusEvent("focusout", { bubbles: true }));
    await tick(10);
  });
}

async function pressKey(init: KeyboardEventInit) {
  await act(async () => {
    window.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ...init }));
    await tick(30);
  });
}

function record(id: string, start: Date, held: number): SessionRecord {
  return { id, start, minutes: 10, held, ended: "you", kind: "stream" };
}

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  clipboardWrite.mockReset();
  document.getElementById("nova-reduce-motion")?.remove();
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: { writeText: clipboardWrite },
  });
  mocks.nova.setSettings.mockResolvedValue(true);
  mocks.nova.applyPreset.mockResolvedValue(true);
  mocks.nova.checkUpdate.mockResolvedValue({ available: false, latestVersion: null, downloadUrl: null });
  mocks.nova.exportDiagnostics.mockResolvedValue({ ok: true, path: "C:\\temp\\diagnostics.zip" });
  mocks.nova.stop.mockResolvedValue(undefined);
  mocks.nova.disconnect.mockResolvedValue(undefined);
  resetState();
});

afterEach(async () => {
  await cleanupRender();
  document.getElementById("nova-reduce-motion")?.remove();
});

describe("truthful stream settings", () => {
  it("supports Custom presets, clamps packet size to 1024, accepts 0 as automatic, and removes the dead latency control", async () => {
    await render(
      <MemoryRouter>
        <StreamSettingsScreen />
      </MemoryRouter>,
    );

    let text = document.body.textContent ?? "";
    expect(text).toContain("1024 to 1500 bytes. 0 is automatic.");
    expect(text).toContain("Suggests Balanced when more than 2% of the data gets lost");
    expect(text).toContain("never changes anything by itself");
    // Stored values such as "P1080" or "LowLatency" are not words for a person.
    expect(text).not.toMatch(/P\d{3,4}|LowLatency|FourKHdr|Hevc|yuv444/);
    expect(text).not.toContain("Minimum latency");
    expect(document.querySelector('input[aria-label="Minimum latency in milliseconds"]')).toBeNull();

    const packet = document.querySelector('input[aria-label="Packet size in bytes"]') as HTMLInputElement | null;
    expect(packet).toBeTruthy();
    expect(packet!.min).toBe("1024");
    expect(packet!.max).toBe("1500");
    expect(packet!.value).toBe(String(mocks.state.settings.packetSize));

    const customPreset = [...document.querySelectorAll(".set-presets button")].find(
      (button) => button.textContent?.trim() === "Custom",
    ) as HTMLButtonElement | undefined;
    expect(customPreset).toBeTruthy();
    await act(async () => {
      customPreset!.click();
      await tick();
    });
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ preset: "Custom" });
    expect(mocks.nova.applyPreset).not.toHaveBeenCalled();

    await clickButtonInGroup("Video format", "HEVC");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ codec: "Hevc", preset: "Custom" });

    await changeNumberInput(packet!, "0");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ packetSize: 0 });

    await changeNumberInput(packet!, "512");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ packetSize: 1024 });

    await changeNumberInput(packet!, "2000");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ packetSize: 1500 });

    const balancedPreset = [...document.querySelectorAll(".set-presets button")].find(
      (button) => button.textContent?.trim() === "Balanced",
    ) as HTMLButtonElement | undefined;
    await act(async () => {
      balancedPreset!.click();
      await tick();
    });
    expect(mocks.nova.applyPreset).toHaveBeenCalledWith("Balanced");
  });
});

describe("truthful settings panes", () => {
  it("reports capture settings saved only after the host confirms the save", async () => {
    let resolveSave!: (value: boolean) => void;
    mocks.nova.setSettings.mockReturnValueOnce(
      new Promise<boolean>((resolve) => {
        resolveSave = resolve;
      }),
    );
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Recording");
    await clickButtonInGroup("Recording frame rate", "120");

    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ recordFps: 120 });
    expect(mocks.toast.ok).not.toHaveBeenCalled();

    await act(async () => {
      resolveSave(true);
      await tick();
    });
    // The new choice shows on the control itself, so success needs no extra message.
    expect(mocks.toast.error).not.toHaveBeenCalled();

    mocks.nova.setSettings.mockResolvedValueOnce(false);
    mocks.toast.ok.mockClear();
    mocks.toast.error.mockClear();
    await clickButtonInGroup("Recording frame rate", "240");
    expect(mocks.toast.ok).not.toHaveBeenCalled();
    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Recording setting not saved",
      "Try again.",
    );
  });

  it("applies reduce motion globally from startup and removes it when switched off", async () => {
    resetState({ settings: { ...baseState.settings, reduceMotion: true } });
    await render(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    );
    expect(document.getElementById("nova-reduce-motion")).not.toBeNull();

    mocks.state = { ...mocks.state, settings: { ...mocks.state.settings, reduceMotion: false } };
    await rerender(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    );
    expect(document.getElementById("nova-reduce-motion")).toBeNull();

    mocks.state = { ...mocks.state, settings: { ...mocks.state.settings, reduceMotion: true } };
    await rerender(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    );
    expect(document.getElementById("nova-reduce-motion")).not.toBeNull();
  });

  it("describes two-way clipboard sync, adds the clipboardSync switch, and uses Ctrl+F6", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Clipboard");
    const text = document.body.textContent ?? "";
    expect(text).toContain("Copy text on one PC and paste it on the other");
    expect(text).toContain("passwords included");
    expect(text).toContain("no images");
    expect(text).toContain("Ctrl+F6");
    expect(text).not.toContain("PC → VM only");
    expect(text).not.toContain("Nothing flows back");
    expect(text).not.toContain("Ctrl+Alt+Shift+V");

    const sync = document.querySelector('button[aria-label="Share copied text between both PCs"]') as HTMLButtonElement | null;
    expect(sync).toBeTruthy();
    await act(async () => {
      sync!.click();
      await tick();
    });
    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ clipboardSync: true });
  });

  it("adds the leaveAction setting, explains each option, and states that panic disconnect stops the PC", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Stream");
    let text = document.body.textContent ?? "";
    expect(text).toContain("When I leave the stream (Ctrl+F9)");
    expect(text).toContain("You choose each time.");
    expect(text).not.toContain("VM keeps running");
    expect(text).not.toContain("38 s");
    expect(text).not.toContain("Cooldown between sessions");
    expect(text).not.toContain("45–90 s");
    expect(text).toContain("shuts itself down");
    expect(text).toContain("about 45 to 90 s");

    const leaveGroup = document.querySelector('[role="radiogroup"][aria-label="When I leave the stream (Ctrl+F9)"]');
    expect(leaveGroup).toBeTruthy();
    const options = [...leaveGroup!.querySelectorAll("button")].map((button) => button.textContent?.trim());
    expect(options).toEqual(["Ask me", "Keep the PC on", "Stop the PC"]);

    await clickButton("Keep the PC on");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ leaveAction: "Keep" });
    await clickButton("Stop the PC");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ leaveAction: "Stop" });

    await clickButton("Shortcuts and controller");
    text = document.body.textContent ?? "";
    expect(text).toContain("Ctrl+Shift+X");
    expect(text).toContain("Stop your PC");
  });

  it("says what keeping the PC on costs", async () => {
    resetState({ settings: { ...baseState.settings, leaveAction: "Keep" } });
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    expect(document.body.textContent).toContain("It uses plan time and as much data as streaming.");
  });

  it("does not present unsupported tunnel or protocol values as host-reported", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Help and logs");
    const text = document.body.textContent ?? "";
    expect(text).not.toMatch(/tunnel/i);
    expect(text).not.toContain("Stream protocol");
    expect(text).not.toContain("negotiated with the host agent");
  });

  it("opens the history page and sums only held time from the last 7 days", async () => {
    const now = new Date("2026-12-22T12:00:00Z");
    const daysAgo = (days: number) => new Date(now.getTime() - days * 24 * 60 * 60 * 1000);
    resetState({
      now,
      recent: [record("a", daysAgo(1), 60), record("outside", new Date(now.getTime() - 7 * 24 * 60 * 60 * 1000 - 1), 40)],
      archive: [record("b", daysAgo(3), 30), record("old", daysAgo(9), 500)],
    });

    await render(
      <MemoryRouter initialEntries={["/settings"]}>
        <Routes>
          <Route path="/settings" element={<SettingsScreen />} />
          <Route path="/history" element={<div>HISTORY ROUTE</div>} />
        </Routes>
      </MemoryRouter>,
    );

    await clickButton("Account");
    const heldRow = [...document.querySelectorAll(".set-row")].find(
      (row) => row.querySelector("b")?.textContent?.trim() === "Kept on, last 7 days",
    );
    expect(heldRow).toBeTruthy();
    expect(heldRow!.textContent).toContain("1h 30m");

    await clickButton("See what each session used");
    expect(document.body.textContent).toContain("HISTORY ROUTE");
  });
});

describe("global shortcuts and fullscreen feedback", () => {
  it("says saved shortcut settings apply from the next stream and only confirms fullscreen after the request resolves", async () => {
    resetState({
      snapshot: { ...baseState.snapshot, state: "Streaming" },
      settings: {
        ...baseState.settings,
        showPerformanceOverlay: false,
        captureSystemKeys: "Fullscreen",
      },
    });
    await render(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    );

    await pressKey({ key: "F8", ctrlKey: true });
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ showPerformanceOverlay: true });
    expect(mocks.toast.info).toHaveBeenCalledWith(
      "Performance overlay on",
      expect.stringContaining("next time you connect"),
    );

    mocks.toast.info.mockClear();
    await pressKey({ key: "F9" });
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ captureSystemKeys: "Always" });
    expect(mocks.toast.info).toHaveBeenCalledWith(
      expect.stringMatching(/always/i),
      expect.stringContaining("next time you connect"),
    );

    mocks.toast.info.mockClear();
    mocks.toast.error.mockClear();
    mocks.nova.setSettings.mockResolvedValueOnce(false);
    await pressKey({ key: "F8", ctrlKey: true });
    expect(mocks.toast.info).not.toHaveBeenCalled();
    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Performance overlay not saved",
      "Try again.",
    );

    let resolveFullscreen!: () => void;
    const requestFullscreen = vi.fn<() => Promise<void>>(
      () =>
        new Promise<void>((resolve) => {
          resolveFullscreen = resolve;
        }),
    );
    Object.defineProperty(document.documentElement, "requestFullscreen", {
      configurable: true,
      value: requestFullscreen,
    });
    mocks.toast.info.mockClear();
    mocks.toast.error.mockClear();
    await pressKey({ key: "F10" });
    expect(mocks.toast.info).not.toHaveBeenCalled();

    await act(async () => {
      resolveFullscreen();
      await tick();
    });
    expect(mocks.toast.info).toHaveBeenCalledWith("Fullscreen", "Press F10 again to leave.");

    requestFullscreen.mockImplementationOnce(async () => {
      throw new Error("blocked");
    });
    mocks.toast.info.mockClear();
    mocks.toast.error.mockClear();
    await pressKey({ key: "F10" });
    expect(mocks.toast.info).not.toHaveBeenCalled();
    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Fullscreen not changed",
      "Windows did not allow it.",
    );

    mocks.toast.warn.mockClear();
    await pressKey({ key: "X", ctrlKey: true, shiftKey: true });
    expect(mocks.toast.warn).toHaveBeenCalledWith(
      "Press Ctrl+Shift+X again",
      "The second press stops your PC.",
    );
  });
});

describe("logs feedback and copy", () => {
  it("reports log copy success or failure and uses the truthful clipboard shortcut and tunnel copy", async () => {
    resetState({
      demo: false,
      settings: { ...baseState.settings, clipboardSync: true },
      logs: [{ t: new Date("2026-12-22T12:00:00Z"), level: "info", msg: "session ready" }],
    });
    await render(
      <MemoryRouter>
        <LogsScreen />
      </MemoryRouter>,
    );

    expect(document.body.textContent).toContain("1 of 1 line");

    clipboardWrite.mockResolvedValueOnce(undefined);
    await clickButton("Copy");
    expect(clipboardWrite).toHaveBeenCalledWith(expect.stringContaining("session ready"));
    expect(mocks.toast.ok).toHaveBeenCalledWith("Logs copied", "1 log line copied to the clipboard.");

    clipboardWrite.mockRejectedValueOnce(new Error("denied"));
    await clickButton("Copy");
    expect(mocks.toast.error).toHaveBeenCalledWith("Copy failed", "The clipboard is unavailable.");

    await clickButton("Client");
    let text = document.body.textContent ?? "";
    expect(text).toContain("clipboard · text sync on · paste hotkey Ctrl+F6");
    expect(text).not.toContain("Ctrl+Alt+Shift+V");

    await clickButton("Diagnostics");
    text = document.body.textContent ?? "";
    expect(text).not.toMatch(/tunnel/i);
    expect(text).not.toContain("host-reported");
  });
});
