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
    lowerQuality: vi.fn(),
    resolveLeave: vi.fn(),
    setSettings: vi.fn(),
    setKeepAlive: vi.fn(),
    start: vi.fn(),
    connect: vi.fn(),
    stop: vi.fn(),
    logout: vi.fn(),
    clearError: vi.fn(),
    setFlag: vi.fn(),
    openPlans: vi.fn(),
    openSupport: vi.fn(),
    openUpdate: vi.fn(),
    runUpdate: vi.fn(),
    checkUpdate: vi.fn(),
    downloadUpdate: vi.fn(),
    runSpeedTest: vi.fn(),
    lastSpeedTest: vi.fn(),
    cancelSpeedTest: vi.fn(),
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
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";
import { shortcut } from "@/lib/nova/platform";
import { HOTKEYS, LOWER_QUALITY_HOTKEY, type StreamQualityState } from "@/lib/nova/types";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

const baseStream = {
  incomingFps: 60,
  decodingFps: 60,
  latencyMs: 10,
  latencyVarianceMs: 1,
  bitrateKbps: 10000,
  audioChannels: 2,
  videoWidth: 1920,
  videoHeight: 1080,
  videoFps: 60,
  firstVideoPacket: true,
  connectionStatus: 0,
};

const offer: StreamQualityState = {
  offer: true,
  lowered: false,
  bitrateKbps: null,
  ceilingKbps: 10000,
  recording: false,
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
    quality: null,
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
  mocks.nova.lowerQuality.mockResolvedValue({ ...offer, offer: false, lowered: true, bitrateKbps: 6000 });
});

afterEach(async () => {
  await cleanupRender();
});

describe("Auto quality offer on the streaming page", () => {
  it("shows no question when the host has not offered one", async () => {
    const view = await render(<StreamingScreen />);
    expect(view.textContent).not.toContain("The connection is weak");
    expect(
      [...document.querySelectorAll("button")].some((b) => b.textContent?.trim() === "Lower the picture quality"),
    ).toBe(false);
  });

  it("offers lowering the picture with a question and lowers only when clicked", async () => {
    mocks.state.quality = { ...offer };
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("The connection is weak");
    expect(view.textContent).toContain(
      "Lower the picture quality for this stream? The stream window closes and opens again.",
    );
    expect(mocks.nova.lowerQuality).not.toHaveBeenCalled();

    await clickButton("Lower the picture quality");
    expect(mocks.nova.lowerQuality).toHaveBeenCalledTimes(1);
    expect(mocks.nova.lowerQuality).toHaveBeenCalledWith(true);
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Picture quality lowered",
      "The stream window opens again in a few seconds.",
    );
  });

  it("keeps everything as it is when the person chooses so", async () => {
    mocks.state.quality = { ...offer };
    mocks.nova.lowerQuality.mockResolvedValue({ ...offer, offer: false });
    await render(<StreamingScreen />);
    await clickButton("Keep it as it is");
    expect(mocks.nova.lowerQuality).toHaveBeenCalledTimes(1);
    expect(mocks.nova.lowerQuality).toHaveBeenCalledWith(false);
    expect(mocks.toast.ok).not.toHaveBeenCalled();
  });

  it("says a recording blocks lowering and offers no lowering button during it", async () => {
    mocks.state.quality = { ...offer, recording: true };
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("The connection is weak");
    expect(view.textContent).toContain("Lowering the picture stops the recording. Stop recording to lower it.");
    expect(
      [...document.querySelectorAll("button")].some((b) => b.textContent?.trim() === "Lower the picture quality"),
    ).toBe(false);
    await clickButton("Keep it as it is");
    expect(mocks.nova.lowerQuality).toHaveBeenCalledWith(false);
  });

  it("shows in the data rate card that this stream uses the lowered rate", async () => {
    mocks.state.quality = { offer: false, lowered: true, bitrateKbps: 12000, ceilingKbps: 20000, recording: false };
    mocks.state.settings = { ...mocks.state.settings, bitrateKbps: 20000 };
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("using 12.0 Mbps for this stream");
    expect(view.textContent).not.toContain("set to 20.0 Mbps");
  });

  it("keeps the set rate in the data rate card when nothing was lowered", async () => {
    const view = await render(<StreamingScreen />);
    expect(view.textContent).toContain("set to 20.0 Mbps");
    expect(view.textContent).not.toContain("for this stream");
  });

  it("says so when the host could not lower the picture", async () => {
    mocks.state.quality = { ...offer };
    mocks.nova.lowerQuality.mockRejectedValue(new Error("failed"));
    await render(<StreamingScreen />);
    await clickButton("Lower the picture quality");
    expect(mocks.toast.error).toHaveBeenCalledWith("The picture was not lowered", "The stream is unchanged.");
  });
});

describe("Auto quality setting and key", () => {
  it("is off by default and turns on only when the switch is used", async () => {
    expect(baseState.settings.autoQuality).toBe(false);
    await render(<StreamSettingsScreen />);
    const sw = document.querySelector<HTMLButtonElement>('button[aria-label="Auto quality"]');
    expect(sw, "Auto quality switch").toBeTruthy();
    expect(sw!.getAttribute("aria-checked")).toBe("false");
    const text = document.body.textContent ?? "";
    expect(text).toContain("Auto quality");
    expect(text).toContain(
      "When the connection is weak for 20 seconds, lowers the picture until you connect again. The stream closes and opens again for that, which takes a few seconds. Off: it only asks first. It never does this while you record.",
    );
    expect(mocks.nova.setSettings).not.toHaveBeenCalled();

    await act(async () => {
      sw!.click();
      await tick();
    });
    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ autoQuality: true });
  });

  it("lists the in-stream key for lowering the picture", () => {
    expect(LOWER_QUALITY_HOTKEY).toBe("Ctrl+Alt+Shift+T");
    expect(HOTKEYS.some((hotkey) => hotkey.keys === LOWER_QUALITY_HOTKEY)).toBe(true);
    expect(shortcut(LOWER_QUALITY_HOTKEY, true)).toBe("⌃⌥⇧T");
    expect(shortcut(LOWER_QUALITY_HOTKEY, false)).toBe("Ctrl+Alt+Shift+T");
  });
});

describe("Auto quality over the host bridge", () => {
  const snapshot = (state: string, updatedAt: string) => ({
    state,
    vmIp: "10.0.0.5",
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    updatedAt,
  });

  it("carries the exact quality fields and keeps the lowered state until the stream ends", async () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);
    await new Promise((resolve) => setTimeout(resolve, 0));

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Streaming", "2026-12-26T10:00:00.000Z"));
    bridge.emit(BridgeEvents.qualityChanged, {
      offer: true,
      lowered: false,
      bitrateKbps: null,
      ceilingKbps: 10000,
      recording: false,
    });
    expect(controller.state.quality).toEqual({
      offer: true,
      lowered: false,
      bitrateKbps: null,
      ceilingKbps: 10000,
      recording: false,
    });

    bridge.responses.set(BridgeMethods.sessionLowerQuality, {
      offer: false,
      lowered: true,
      bitrateKbps: 6000,
      ceilingKbps: 10000,
      recording: false,
    });
    const lowered = await controller.lowerQuality(true);
    expect(bridge.invoked(BridgeMethods.sessionLowerQuality)[0].payload).toEqual({ accept: true });
    expect(lowered).toEqual({
      offer: false,
      lowered: true,
      bitrateKbps: 6000,
      ceilingKbps: 10000,
      recording: false,
    });
    expect(controller.state.quality?.bitrateKbps).toBe(6000);

    // "Keep it as it is" travels over the same method with accept false.
    bridge.responses.set(BridgeMethods.sessionLowerQuality, {
      offer: false,
      lowered: true,
      bitrateKbps: 6000,
      ceilingKbps: 10000,
      recording: false,
    });
    await controller.lowerQuality(false);
    expect(bridge.invoked(BridgeMethods.sessionLowerQuality)[1].payload).toEqual({ accept: false });

    // Bad payloads are never adopted as host truth.
    bridge.emit(BridgeEvents.qualityChanged, { offer: true });
    expect(controller.state.quality?.bitrateKbps).toBe(6000);

    bridge.emit(BridgeEvents.snapshotChanged, snapshot("KeepAlive", "2026-12-26T10:05:00.000Z"));
    expect(controller.state.quality).toBeNull();
    controller.dispose();
  });

  it("refuses to lower outside a live stream", async () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);
    await new Promise((resolve) => setTimeout(resolve, 0));
    bridge.emit(BridgeEvents.snapshotChanged, snapshot("Ready", "2026-12-26T10:00:00.000Z"));

    await expect(controller.lowerQuality(true)).resolves.toBeNull();
    expect(bridge.invoked(BridgeMethods.sessionLowerQuality)).toHaveLength(0);
    controller.dispose();
  });
});
