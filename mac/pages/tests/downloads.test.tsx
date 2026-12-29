import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import type { ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { DownloadGuard } from "@/components/nova/DownloadGuard";
import { downloadGuardText } from "@/components/nova/downloadsCopy";
import { DESKTOP_ALERTS_STORAGE_KEY } from "@/components/nova/desktopAlerts";
import type { DownloadsStatus } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

const NOW = new Date("2026-12-19T12:00:00.000Z");

let bridge: FakeBridge;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

function status(over: Partial<DownloadsStatus> = {}): DownloadsStatus {
  return {
    armed: false,
    phase: "off",
    helper: "unknown",
    steam: "unknown",
    epic: "unknown",
    quietLeftSec: null,
    turnOffAt: null,
    reason: null,
    ...over,
  };
}

function enableAlerts(events: Partial<Record<"ready" | "low" | "lost" | "done", boolean>> = {}) {
  localStorage.setItem(
    DESKTOP_ALERTS_STORAGE_KEY,
    JSON.stringify({ enabled: true, events: { ready: true, low: true, lost: true, done: true, ...events } }),
  );
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(NOW);
  localStorage.clear();
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  enableAlerts();
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  delete (window as unknown as { nova?: FakeBridge }).nova;
  vi.useRealTimers();
});

async function settle(): Promise<void> {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

async function mount(node: ReactNode = <DownloadGuard />): Promise<HTMLDivElement> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(<MemoryRouter>{node}</MemoryRouter>);
  });
  await settle();
  return container;
}

function switchButton(target: HTMLElement): HTMLButtonElement {
  return target.querySelector('button[role="switch"]') as HTMLButtonElement;
}

describe("downloadGuardText", () => {
  const cases: Array<[Partial<DownloadsStatus>, string | null]> = [
    [{ phase: "off" }, null],
    [{ phase: "watching", armed: true }, "Ready. It turns off only after it sees a game downloading."],
    [{ phase: "watching", armed: true, steam: "downloading" }, "Steam is downloading."],
    [{ phase: "watching", armed: true, epic: "downloading" }, "Epic is downloading."],
    [{ phase: "watching", armed: true, steam: "downloading", epic: "downloading" }, "Steam and Epic are downloading."],
    [{ phase: "waiting", armed: true, quietLeftSec: 120 }, "Nothing is downloading. 2:00 left of 5 minutes."],
    [
      { phase: "waiting", armed: true, quietLeftSec: 0 },
      "Someone is using your PC. It waits 10 minutes after the last key, mouse or controller use.",
    ],
    [{ phase: "waiting", armed: true, quietLeftSec: 0, reason: "upload" }, "A file is being sent to your PC. Your PC stays on until it is done."],
    [{ phase: "ask", armed: true, turnOffAt: new Date(NOW.getTime() + 90_000).toISOString() }, "Your PC turns off in 1:30."],
    [{ phase: "turningOff", armed: false }, "Turning off your PC…"],
    [
      { phase: "blocked", armed: true, reason: "helperOld" },
      "The helper on your cloud PC needs an update before it can watch downloads.",
    ],
    [{ phase: "blocked", armed: true, reason: "linkOff" }, "The PC helper is not connected. Your PC stays on."],
    [{ phase: "blocked", armed: true, reason: "unknown" }, "Can't tell if a game is downloading. Your PC stays on."],
    [
      { phase: "blocked", armed: false, reason: "notifyFailed" },
      "Couldn't show the warning, so your PC stays on. Allow notifications in System Settings, then turn this on again.",
    ],
    [
      { phase: "blocked", armed: false, reason: "slept" },
      "Your Mac slept, so your PC stays on. Turn this on again if you want.",
    ],
    [{ phase: "blocked", armed: false, reason: "stopFailed" }, "Your PC did not turn off. Stop it here."],
  ];
  it.each(cases)("says the right words for %j", (partial, expected) => {
    expect(downloadGuardText(status(partial), NOW.getTime())?.text ?? null).toBe(expected);
  });
});

describe("DownloadGuard", () => {
  it("is off until switched on, then shows the helper's answer", async () => {
    bridge.responses.set("downloads.get", status());
    bridge.responses.set("downloads.set", status({ armed: true, phase: "watching", helper: "ready", steam: "none", epic: "none" }));
    const target = await mount();

    expect(target.textContent).toContain("Turn off when downloads finish");
    expect(target.textContent).toContain("Watches Steam and Epic games only.");
    expect(switchButton(target).getAttribute("aria-checked")).toBe("false");
    expect(target.textContent).not.toContain("Ready.");

    await act(async () => switchButton(target).click());
    await settle();
    expect(bridge.invoked("downloads.set")).toHaveLength(1);
    expect(bridge.lastPayload("downloads.set")).toEqual({ on: true });
    expect(switchButton(target).getAttribute("aria-checked")).toBe("true");
    expect(target.textContent).toContain("Ready. It turns off only after it sees a game downloading.");
  });

  it("counts down the two minutes, keeps the PC on, and updates from the host", async () => {
    const ask = status({
      armed: true,
      phase: "ask",
      helper: "ready",
      steam: "none",
      epic: "none",
      turnOffAt: new Date(NOW.getTime() + 90_000).toISOString(),
    });
    bridge.responses.set("downloads.get", ask);
    bridge.responses.set("downloads.cancel", status());
    const target = await mount();

    expect(target.textContent).toContain("Your PC turns off in 1:30.");
    expect(target.querySelector('[role="timer"]')).toBeTruthy();
    act(() => vi.advanceTimersByTime(1000));
    expect(target.textContent).toContain("Your PC turns off in 1:29.");

    const keep = Array.from(target.querySelectorAll("button")).find((b) => b.textContent?.trim() === "Keep it on")!;
    await act(async () => keep.click());
    await settle();
    expect(bridge.invoked("downloads.cancel")).toHaveLength(1);
    expect(bridge.lastPayload("downloads.cancel")).toEqual({});
    expect(switchButton(target).getAttribute("aria-checked")).toBe("false");
    expect(target.textContent).not.toContain("Your PC turns off in");
  });

  it("follows host events after mounting", async () => {
    bridge.responses.set("downloads.get", status({ armed: true, phase: "watching", helper: "ready", steam: "none", epic: "none" }));
    const target = await mount();
    await act(async () => {
      bridge.emit("downloads.changed", status({ armed: true, phase: "watching", helper: "ready", steam: "downloading", epic: "none" }));
    });
    expect(target.textContent).toContain("Steam is downloading.");
  });

  it("links to the PC helper when the helper is old", async () => {
    bridge.responses.set(
      "downloads.get",
      status({ armed: true, phase: "blocked", helper: "old", reason: "helperOld" }),
    );
    const target = await mount();
    expect(target.textContent).toContain(
      "The helper on your cloud PC needs an update before it can watch downloads.",
    );
    expect(target.textContent).toContain("PC helper settings");
  });

  it("stays off and explains when Mac notifications are off", async () => {
    localStorage.clear();
    bridge.responses.set("downloads.get", status({ armed: true, phase: "watching", helper: "ready" }));
    const target = await mount();
    expect(target.textContent).toContain("Turn on Mac notifications first, in Settings.");
    expect(switchButton(target).disabled).toBe(true);
  });
});
