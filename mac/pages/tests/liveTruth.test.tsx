import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    state: {} as Record<string, any>,
    applyPreset: vi.fn(),
    hideStream: vi.fn(),
    resolveLeave: vi.fn(),
    setSettings: vi.fn(),
    setKeepAlive: vi.fn(),
    connect: vi.fn(),
    stop: vi.fn(),
    takeScreenshot: vi.fn(),
    pasteToVm: vi.fn(),
    createClipboardPasteCommand: vi.fn(),
    startRecording: vi.fn(),
    pauseRecording: vi.fn(),
    resumeRecording: vi.fn(),
    stopRecording: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { StreamingScreen } from "@/components/nova/screens/StreamingScreen";
import { KeepAliveScreen } from "@/components/nova/screens/KeepAliveScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

const baseStream = {
  incomingFps: 120,
  decodingFps: 120,
  latencyMs: 10,
  latencyVarianceMs: 1,
  bitrateKbps: 30000,
  audioChannels: 2,
  videoWidth: 1920,
  videoHeight: 1080,
  videoFps: 120,
  firstVideoPacket: true,
  connectionStatus: 0,
};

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
    root!.render(<MemoryRouter>{node}</MemoryRouter>);
    await tick();
  });
  await act(async () => {
    await tick(80);
  });
  return container;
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
  for (const fn of Object.values(mocks.nova)) {
    if (typeof fn === "function" && "mockReset" in fn) fn.mockReset();
  }
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.state = {
    ...baseState,
    demo: false,
    settings: { ...baseState.settings },
    snapshot: { ...baseState.snapshot },
    stream: { ...baseStream },
    latencyHistory: [],
    bitrateHistory: [],
    recent: [...baseState.recent],
    archive: [...baseState.archive],
    plan: baseState.plan ? { ...baseState.plan } : null,
  };
  mocks.nova.state = mocks.state;
  mocks.nova.applyPreset.mockResolvedValue(true);
  mocks.nova.hideStream.mockResolvedValue(true);
  mocks.nova.resolveLeave.mockResolvedValue(true);
  mocks.nova.setSettings.mockResolvedValue(true);
  mocks.nova.stop.mockResolvedValue(undefined);
  mocks.nova.connect.mockResolvedValue(undefined);
  mocks.nova.takeScreenshot.mockResolvedValue("C:\\shots\\frame.png");
  mocks.nova.pasteToVm.mockResolvedValue({ ok: true });
  mocks.nova.createClipboardPasteCommand.mockImplementation((text?: string) => ({
    hotkey: "Ctrl+F6",
    text,
  }));
});

afterEach(async () => {
  await cleanupRender();
  Object.defineProperty(navigator, "clipboard", { value: undefined, configurable: true });
});

function setHighDemandLoss() {
  mocks.state.settings = {
    ...mocks.state.settings,
    fps: 120,
    bitrateKbps: 30000,
    autoFallback: true,
  };
  mocks.state.stream = {
    ...mocks.state.stream,
    networkDropPercent: 5,
  };
}

/** The page behind the dialog has a Stop PC button too. */
const clickStopInDialog = () =>
  act(async () => {
    document.querySelector<HTMLButtonElement>("#nova-leave-stop")!.click();
    await tick();
  });

describe("streaming auto-fallback suggestion", () => {
  it("suggests Balanced on packet loss without changing any setting", async () => {
    setHighDemandLoss();
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("Use Balanced");
    expect(view.textContent).toContain("Keep current");
    expect(mocks.nova.applyPreset).not.toHaveBeenCalled();
    expect(mocks.nova.setSettings).not.toHaveBeenCalled();
  });

  it("applies Balanced only after the user clicks Use Balanced", async () => {
    setHighDemandLoss();
    await render(<StreamingScreen />);
    await clickButton("Use Balanced");
    expect(mocks.nova.applyPreset).toHaveBeenCalledTimes(1);
    expect(mocks.nova.applyPreset).toHaveBeenCalledWith("Balanced");
  });

  it("offers no suggestion when autoFallback is off", async () => {
    setHighDemandLoss();
    mocks.state.settings = { ...mocks.state.settings, autoFallback: false };
    const view = await render(<StreamingScreen />);
    expect(view.textContent).not.toContain("Use Balanced");
    expect(view.textContent).not.toContain("of the data");
    expect(mocks.nova.applyPreset).not.toHaveBeenCalled();
  });

  it("dismisses the suggestion on Keep current without applying anything", async () => {
    setHighDemandLoss();
    const view = await render(<StreamingScreen />);
    await clickButton("Keep current");
    expect(view.textContent).not.toContain("Use Balanced");
    expect(mocks.nova.applyPreset).not.toHaveBeenCalled();
  });
});
describe("leaving a live stream", () => {
  it("offers Hide stream, keep PC on and Stop PC without a keep-alive checkbox", async () => {
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("Hide stream, keep PC on");
    expect(view.textContent).toContain("Stop PC");
    expect(view.textContent).toContain("Ctrl+Shift+X");
    expect(view.textContent).not.toContain("Keep the VM running after you disconnect");
  });

  it("hideStream keeps the PC on and never stops it", async () => {
    await render(<StreamingScreen />);
    await clickButton("Hide stream, keep PC on");
    expect(mocks.nova.hideStream).toHaveBeenCalledTimes(1);
    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(mocks.nova.setKeepAlive).not.toHaveBeenCalled();
  });

  it("Stop PC asks the controller to stop the PC", async () => {
    mocks.state.settings = { ...mocks.state.settings, confirmStop: false };
    await render(<StreamingScreen />);
    await clickButton("Stop PC");
    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
    expect(mocks.nova.hideStream).not.toHaveBeenCalled();
  });
});
describe("leave dialog on keep-alive", () => {
  function keepAliveState(overrides: Record<string, unknown> = {}) {
    mocks.state.snapshot = {
      ...mocks.state.snapshot,
      state: "KeepAlive",
      vmIp: "10.0.0.5",
      timeLeftMinutes: 900,
      keepAliveEnabled: true,
      leavePrompt: false,
      holdAtRisk: false,
      ...overrides,
    };
    mocks.state.resetAt = new Date("2025-02-01T00:00:00Z");
  }

  it("renders the leave prompt above the keep-alive screen", async () => {
    keepAliveState({ leavePrompt: true });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("Your PC is staying on");
    expect(view.textContent).toContain("Keep your PC running?");
    expect(view.textContent).toContain("Keep it on");
    expect(view.textContent).toContain("Stop PC");
    expect(view.textContent).toContain("Remember my choice");
    expect(document.querySelector('[role="dialog"]')).toBeTruthy();
  });

  it("says why the stream dropped while it is being brought back", async () => {
    keepAliveState({ holdAtRisk: true, streamFailure: "weak-network" });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("The stream dropped");
    expect(view.textContent).toContain("Your internet could not carry the picture.");
    expect(view.textContent).toContain("The app is reconnecting.");
    expect(view.textContent).not.toContain("The last stream dropped");
  });

  it("keeps the reason, calmly, once the PC is safe again", async () => {
    keepAliveState({ streamFailure: "lost" });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("The last stream dropped");
    expect(view.textContent).toContain("The connection to your PC broke off.");
    expect(view.querySelector('[role="alert"]')).toBeNull();
  });

  it("shows no reason after an ordinary hide", async () => {
    keepAliveState({ streamFailure: null });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).not.toContain("The last stream dropped");
  });

  it("traps focus inside the dialog and Escape keeps the PC on", async () => {
    keepAliveState({ leavePrompt: true });
    await render(<KeepAliveScreen />);
    expect(document.activeElement?.id).toBe("nova-leave-keep");

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", bubbles: true, cancelable: true }));
      await tick();
    });
    expect(document.activeElement?.id).toBe("nova-leave-stop");

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", bubbles: true, cancelable: true }));
      await tick();
    });
    expect(document.activeElement?.tagName).toBe("INPUT");

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
      await tick();
    });
    expect(mocks.nova.resolveLeave).toHaveBeenCalledWith(true);
  });

  it("answers Keep it on and Stop PC directly when remember is unchecked", async () => {
    keepAliveState({ leavePrompt: true });
    await render(<KeepAliveScreen />);

    await clickButton("Keep it on");
    expect(mocks.nova.resolveLeave).toHaveBeenLastCalledWith(true);
    expect(mocks.nova.setSettings).not.toHaveBeenCalled();

    await clickStopInDialog();
    expect(mocks.nova.resolveLeave).toHaveBeenLastCalledWith(false);
    expect(mocks.nova.setSettings).not.toHaveBeenCalled();
  });

  it("saves the remembered leave action before resolving the prompt", async () => {
    const order: string[] = [];
    mocks.nova.setSettings.mockImplementation(async () => {
      order.push("settings");
      return true;
    });
    mocks.nova.resolveLeave.mockImplementation(async (keep: boolean) => {
      order.push(`resolve:${keep}`);
      return true;
    });
    keepAliveState({ leavePrompt: true });
    await render(<KeepAliveScreen />);

    const checkbox = document.querySelector(".leave-remember input") as HTMLInputElement;
    await act(async () => {
      checkbox.click();
      await tick();
    });
    await clickButton("Keep it on");
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ leaveAction: "Keep" });
    expect(mocks.nova.resolveLeave).toHaveBeenLastCalledWith(true);
    expect(order).toEqual(["settings", "resolve:true"]);

    order.length = 0;
    await clickStopInDialog();
    expect(mocks.nova.setSettings).toHaveBeenLastCalledWith({ leaveAction: "Stop" });
    expect(mocks.nova.resolveLeave).toHaveBeenLastCalledWith(false);
    expect(order).toEqual(["settings", "resolve:false"]);
  });
});
describe("keep-alive warning and copy", () => {
  function keepAliveState(overrides: Record<string, unknown> = {}) {
    mocks.state.snapshot = {
      ...mocks.state.snapshot,
      state: "KeepAlive",
      vmIp: "10.0.0.5",
      timeLeftMinutes: 900,
      keepAliveEnabled: true,
      leavePrompt: false,
      holdAtRisk: false,
      ...overrides,
    };
    mocks.state.resetAt = new Date("2025-02-01T00:00:00Z");
  }

  it("explains the hidden stream and shows no risk warning when the hold is safe", async () => {
    keepAliveState();
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("The stream is hidden, not closed");
    expect(view.textContent).toContain("plan time");
    expect(view.textContent).toMatch(/as much data as a visible\s+(stream|one)/);
    expect(view.textContent).not.toContain("The stream dropped");
  });

  it("warns when the hold is at risk and offers a working Connect now button", async () => {
    keepAliveState({ holdAtRisk: true });
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("The stream dropped");
    expect(view.textContent).toContain("reconnecting");
    expect(view.textContent).toContain("within about a minute");
    expect(view.textContent).toContain("Connect now");
    await clickButton("Connect now");
    expect(mocks.nova.connect).toHaveBeenCalledWith(mocks.state.settings);
  });

  it("says nothing about an unknown reset date", async () => {
    keepAliveState();
    mocks.state.resetAt = null;
    const view = await render(<KeepAliveScreen />);
    expect(view.textContent).toContain("plan time left");
    expect(view.textContent).not.toMatch(/resets|not reported/i);
  });
});
describe("streaming truth and clipboard", () => {
  it("shows waiting for data instead of invented sparkline values when history is empty", async () => {
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("Waiting for data");
    const sparkCards = [...document.querySelectorAll(".spark-card")];
    expect(sparkCards.length).toBe(2);
    for (const card of sparkCards) {
      expect(card.querySelectorAll("polyline").length).toBe(0);
    }
  });

  it("draws real sparkline data when the host has reported history", async () => {
    mocks.state.latencyHistory = [18, 22, 30];
    mocks.state.bitrateHistory = [21000, 24000, 20000];
    const view = await render(<StreamingScreen />);
    expect(view.textContent).not.toContain("Waiting for data");
    expect(document.querySelectorAll(".spark-card polyline").length).toBeGreaterThan(0);
  });

  it("shows Ctrl+F6 as the paste shortcut and reports Sent to the PC", async () => {
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("Ctrl+F6");
    expect(view.textContent).not.toContain("Ctrl+Alt+Shift+V");

    const input = document.querySelector(
      'input[aria-label="Text to send to your PC"]',
    ) as HTMLInputElement;
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
    await act(async () => {
      setter.call(input, "hello from the launcher");
      input.dispatchEvent(new Event("input", { bubbles: true }));
      await tick();
    });
    await clickButton("Send");
    expect(mocks.nova.createClipboardPasteCommand).toHaveBeenCalledWith("hello from the launcher");
    expect(mocks.nova.pasteToVm).toHaveBeenCalledWith("hello from the launcher");
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Sent to the PC",
      expect.stringMatching(/in the stream|to the stream window/),
    );
    expect(mocks.toast.ok).not.toHaveBeenCalledWith(
      expect.stringContaining("Staged for the VM"),
      expect.anything(),
    );
  });

  it("reports IP copied only after the clipboard write resolves", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    mocks.state.vmIp = "10.0.0.5";
    await render(<StreamingScreen />);
    await clickButton("Copy address");
    expect(writeText).toHaveBeenCalledWith("10.0.0.5");
    expect(mocks.toast.ok).toHaveBeenCalledWith("IP copied", "10.0.0.5 is on your clipboard.");
  });

  it("does not claim IP copied when the clipboard write fails", async () => {
    const writeText = vi.fn().mockRejectedValue(new Error("blocked"));
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    mocks.state.vmIp = "10.0.0.5";
    await render(<StreamingScreen />);
    await clickButton("Copy address");
    expect(writeText).toHaveBeenCalledWith("10.0.0.5");
    expect(mocks.toast.ok).not.toHaveBeenCalled();
    expect(mocks.toast.error).toHaveBeenCalledWith("IP not copied", "The clipboard write failed.");
  });

  it("passes the configured screenshot format to the host", async () => {
    mocks.state.settings = { ...mocks.state.settings, screenshotFormat: "JPEG" };
    await render(<StreamingScreen />);
    await clickButton("Screenshot");
    expect(mocks.nova.takeScreenshot).toHaveBeenCalledWith("JPEG");
  });

  it("says nothing about an unknown reset date", async () => {
    mocks.state.resetAt = null;
    const view = await render(<StreamingScreen />);
    expect(view.textContent).not.toMatch(/resets|not reported/i);
  });
});