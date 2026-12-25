import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import type { SpeedTestProgress, SpeedTestResult } from "@/bridge/types";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    setSettings: vi.fn(),
    applyPreset: vi.fn(),
    clearError: vi.fn(),
    start: vi.fn(),
    connect: vi.fn(),
    logout: vi.fn(),
    openPlans: vi.fn(),
    setFlag: vi.fn(),
    openSupport: vi.fn(),
    openUpdate: vi.fn(),
    runUpdate: vi.fn(),
    checkUpdate: vi.fn(),
    downloadUpdate: vi.fn(),
    runSpeedTest: vi.fn(),
    lastSpeedTest: vi.fn(),
    cancelSpeedTest: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { ErrorScreen } from "@/components/nova/screens/ErrorScreen";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";
import { SpeedtestScreen } from "@/components/nova/screens/SpeedtestScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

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

function renderError(reason: string) {
  return render(
    <MemoryRouter initialEntries={[`/error/${reason}`]}>
      <Routes>
        <Route path="/error/:reason" element={<ErrorScreen />} />
      </Routes>
    </MemoryRouter>,
  );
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

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.state = {
    ...baseState,
    demo: false,
    settings: { ...baseState.settings },
    client: { ...baseState.client },
    flags: { ...baseState.flags },
    snapshot: { ...baseState.snapshot },
  };
  mocks.nova.applyPreset.mockResolvedValue(true);
  mocks.nova.checkUpdate.mockResolvedValue({ available: false, latestVersion: null, downloadUrl: null });
  mocks.nova.lastSpeedTest.mockResolvedValue(null);
});

afterEach(async () => {
  await cleanupRender();
});

describe("honest host controls", () => {
  it("routes unavailable error actions to support or the installer download in host mode", async () => {
    await renderError("clientMissing");
    expect(document.body.textContent).toContain("Antcloud is incomplete");
    expect(document.body.textContent).toContain("A part of this app is missing. Install Antcloud again.");
    expect(document.body.textContent).not.toContain("Contact support");
    expect(mocks.nova.openSupport).not.toHaveBeenCalled();
    expect(mocks.nova.start).not.toHaveBeenCalled();

    await cleanupRender();
    await renderError("maintenanceFull");
    expect(document.body.textContent).not.toContain("Notify me");
    expect(document.body.textContent).toContain("Contact support for the current status");
    await clickButton("Contact support");
    expect(mocks.nova.openSupport).toHaveBeenCalledTimes(1);

    await cleanupRender();
    await renderError("compatibility");
    expect(document.body.textContent).not.toContain("Update client");
    expect(document.body.textContent).not.toContain("takes under a minute");
    await clickButton("Download installer");
    expect(mocks.nova.openUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.runUpdate).not.toHaveBeenCalled();
  });

  it("preserves demo error actions", async () => {
    mocks.state.demo = true;
    await renderError("maintenanceFull");
    expect(document.body.textContent).toContain("Notify me");
    await clickButton("Notify me");
    expect(mocks.nova.openSupport).not.toHaveBeenCalled();
    expect(mocks.toast.ok).toHaveBeenCalledWith("We'll ping you", expect.any(String));
  });

  it("does not offer fake startup controls in host mode", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Alerts and motion");
    const text = document.body.textContent ?? "";
    expect(document.querySelector('button[aria-label="Open at login"]')).toBeNull();
    expect(document.querySelector('button[aria-label="Preflight before start"]')).toBeNull();
    // Settings that would do nothing are left out instead of listed as unavailable.
    expect(text).not.toContain("Open Antcloud when this PC starts");
    expect(text).not.toContain("Not configurable");
    expect(text).not.toContain("Desktop only");
    expect(text).not.toContain("Resume the last stream preset");
    expect(text).not.toContain("Unavailable");
    expect(text).not.toContain("15 min");
    expect(document.querySelector('button[aria-label="Resume preset"]')).toBeNull();
  });

  it("shows host shortcuts as supported and read-only", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Shortcuts and controller");
    const text = document.body.textContent ?? "";
    expect(text).toContain("They can't be changed");
    expect(text).toContain("Ctrl+F6");
    expect(text).not.toContain("Ctrl+Alt+Shift+V");
    expect([...document.querySelectorAll("button")].some((button) => button.textContent?.trim() === "Change")).toBe(false);
  });

  it("shows manual host update results inline and offers the direct installer download", async () => {
    mocks.state.client = { ...mocks.state.client, version: "1.4.2", latestVersion: "9.9.9-fallback" };
    mocks.nova.checkUpdate.mockResolvedValue({ available: true, latestVersion: "2.0.0", downloadUrl: "https://updates.example.test/antcloud" });
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Updates");
    let text = document.body.textContent ?? "";
    const versions = [...document.querySelectorAll(".set-row")].map((row) => row.textContent ?? "");
    expect(versions.some((row) => row.startsWith("App"))).toBe(true);
    expect(versions.some((row) => row.startsWith("Stream window") && row.includes("1.4.2"))).toBe(true);
    expect(text).toContain("Not checked");
    expect(text).not.toContain("9.9.9-fallback");
    expect(text).toContain("Nothing is installed automatically.");
    expect(text).not.toContain("restart the launcher");
    expect(text).not.toContain("apply on restart");
    await clickButton("Check now");
    expect(mocks.nova.checkUpdate).toHaveBeenCalledTimes(1);
    text = document.body.textContent ?? "";
    expect(text).toContain("Update available");
    expect(text).toContain("2.0.0");
    expect(text).toContain("Download installer");
    expect(text).not.toContain("Open update page");
    expect(text).not.toContain("9.9.9-fallback");
    expect(text).not.toContain("update banner");
    expect(mocks.nova.runUpdate).not.toHaveBeenCalled();
    expect(mocks.nova.downloadUpdate).not.toHaveBeenCalled();
    expect(mocks.toast.info).toHaveBeenCalledWith("Update available", expect.stringContaining("2.0.0"));
    await clickButton("Download installer");
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();
    text = document.body.textContent ?? "";
    expect(text).toContain("Download Antcloud's own installer?");
    expect(text).toContain("It opens in your browser");
    expect(text).toContain("overwrite this version");
    await clickButton("Download it");
    expect(mocks.nova.openUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.runUpdate).not.toHaveBeenCalled();
    expect(mocks.nova.downloadUpdate).not.toHaveBeenCalled();
  });

  it("deduplicates diagnostics and keeps host error copy truthful", async () => {
    await renderError("vmissue");
    let text = document.body.textContent ?? "";
    let diagnostics = [...document.querySelectorAll("button")].filter((button) => button.textContent?.trim() === "Open logs");
    expect(text).toContain("ERR VM_FAULT");
    expect(text).not.toContain("timed out after 30 s");
    expect(diagnostics).toHaveLength(1);

    await cleanupRender();
    await renderError("offline");
    text = document.body.textContent ?? "";
    diagnostics = [...document.querySelectorAll("button")].filter((button) => button.textContent?.trim() === "Open logs");
    expect(text).toContain("ERR OFFLINE");
    expect(text).not.toContain("keeps your disk safe");
    expect(diagnostics).toHaveLength(1);

    await cleanupRender();
    await renderError("maintenanceFull");
    text = document.body.textContent ?? "";
    diagnostics = [...document.querySelectorAll("button")].filter((button) => button.textContent?.trim() === "Open logs");
    expect(text).toContain("ERR MAINTENANCE");
    expect(text).not.toContain("ETA 22:40");
    expect(diagnostics).toHaveLength(1);
  });

  it("shows a toast when a preset application fails", async () => {
    mocks.nova.applyPreset.mockResolvedValue(false);
    await render(
      <MemoryRouter>
        <StreamSettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Competitive");
    expect(mocks.nova.applyPreset).toHaveBeenCalledWith("Competitive");
    expect(mocks.toast.error).toHaveBeenCalledWith("Preset not applied", expect.stringContaining("Competitive"));
  });

  it("honors cancellation and ignores late progress and results", async () => {
    let onProgress: ((progress: SpeedTestProgress) => void) | undefined;
    let resolveRun!: (result: SpeedTestResult | null) => void;
    mocks.nova.runSpeedTest.mockImplementation((progress?: (p: SpeedTestProgress) => void) => {
      onProgress = progress;
      return new Promise<SpeedTestResult | null>((resolve) => {
        resolveRun = resolve;
      });
    });

    await render(
      <MemoryRouter>
        <SpeedtestScreen />
      </MemoryRouter>,
    );
    await clickButton("Start test");
    expect(mocks.nova.runSpeedTest).toHaveBeenCalledTimes(1);
    await clickButton("Cancel");
    expect(mocks.nova.cancelSpeedTest).toHaveBeenCalledTimes(1);
    expect(document.body.textContent).toContain("Start test");

    await act(async () => {
      onProgress?.({ stage: "download", fraction: 0.5, detail: "late progress" });
      await tick(10);
    });
    expect(document.body.textContent).not.toContain("MEASURING DOWNLOAD");
    expect(document.body.textContent).not.toContain("late progress");

    await act(async () => {
      resolveRun({ verdict: "excellent", latencyMs: 99, completedAt: new Date().toISOString() });
      await tick(40);
    });
    expect(document.body.textContent).not.toContain("Test again");
    expect(document.body.textContent).not.toContain("99");
  });
});
