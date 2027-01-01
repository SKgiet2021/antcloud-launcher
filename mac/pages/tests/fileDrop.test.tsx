import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { FakeBridge } from "./fakeBridge";

const h = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
  nova: { setSettings: vi.fn(), stop: vi.fn(), start: vi.fn(), connect: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", () => ({
  nova: h.nova,
  useNova: () => h.state,
  toast: h.toast,
}));
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: vi.fn(),
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { FileDrop } from "@/components/nova/FileDrop";

let bridge: FakeBridge;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
let userAgent: PropertyDescriptor | undefined;

const plan = {
  planName: "Pro",
  isPaid: true,
  leftMinutes: 120,
  totalMinutes: 120,
  usedMinutes: 0,
  accountName: null,
};

function makeState(state: string) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state, keepAliveEnabled: false, reconnectOffered: false },
    plan,
    totalMinutes: 120,
    remaining: 120,
    reserveMinutes: 12,
    projection: { kind: "none" },
    segments: [],
    recent: [],
    archive: [],
    earlier: { count: 0, minutes: 0 },
    settings: {
      preflight: true,
      recommendProfile: false,
      preset: "Balanced",
      resolution: "P1080",
      fps: 60,
      bitrateKbps: 20000,
      codec: "Auto",
      leaveAction: "Ask",
    },
    machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
    client: { version: "1.0.0" },
    caps: { h264: true, hevc: true, av1: true, hdr: true, yuv444: false, maxFps: 120, maxWidth: 2560 },
    capsKnown: true,
    flags: { nightPlan: false, maintenance: "none" },
    night: { isOpen: true, nextOpen: null },
    vmIp: "10.0.0.2",
    readySecLeft: 30,
    cooldownSecLeft: null,
    connectStage: 0,
    bootStep: 4,
    queuePosition: null,
    queueAttempt: null,
    queueNextAttemptAt: null,
    queueLastResult: null,
    sessionSec: 0,
    heldSec: 0,
    now: new Date(2026, 11, 23, 12, 0, 0),
    launcherVersion: "1.0.0",
  };
}

beforeEach(() => {
  userAgent = Object.getOwnPropertyDescriptor(window.navigator, "userAgent");
  Object.defineProperty(window.navigator, "userAgent", { value: "Macintosh", configurable: true });
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  bridge.responses.set("link.status", { available: true, state: "connected", canSignIn: false });
  bridge.responses.set("files.list", { helper: "ready", items: [] });
  bridge.responses.set("files.send", {
    helper: "ready",
    items: [{ id: "f-1", name: "photo.jpg", totalBytes: 10, sentBytes: 0, state: "queued" }],
  });
  bridge.responses.set("games.list", { helper: "ready", games: [] });
  for (const fn of Object.values(h.toast)) fn.mockReset();
  h.state = makeState("Streaming");
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  delete (window as unknown as { nova?: FakeBridge }).nova;
  if (userAgent) Object.defineProperty(window.navigator, "userAgent", userAgent);
  else delete (window.navigator as unknown as { userAgent?: string }).userAgent;
});

async function mount(page = "/"): Promise<HTMLDivElement> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(
      <MemoryRouter initialEntries={[page]}>
        <FileDrop />
      </MemoryRouter>,
    );
    await Promise.resolve();
    await Promise.resolve();
  });
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 0));
  });
  return container;
}

function dragEvent(name: string, detail: unknown): void {
  window.dispatchEvent(new CustomEvent(name, { detail }));
}

describe("File drop", () => {
  it.each(["/", "/streaming", "/keepalive", "/settings"])("shows the hint and sends dropped files on %s", async (page) => {
    const target = await mount(page);
    await act(async () => dragEvent("nova-files-drag", { active: true }));
    expect(target.textContent).toContain("Send to your PC");
    expect(target.textContent).toContain("It goes to Downloads\\From Mac on your PC.");

    await act(async () => dragEvent("nova-files-dropped", { paths: ["/Users/me/photo.jpg"] }));
    expect(bridge.invoked("files.send")).toHaveLength(1);
    expect(bridge.lastPayload("files.send")).toEqual({ paths: ["/Users/me/photo.jpg"] });
    expect(target.textContent).toBe("");
    // Pages without the list of files say where it is.
    expect(h.toast.info).toHaveBeenCalledTimes(page === "/settings" ? 1 : 0);
  });

  it("says why nothing was sent when the PC is off", async () => {
    h.state = makeState("Idle");
    bridge.responses.set("link.status", { available: true, state: "off", canSignIn: false });
    await mount();
    await act(async () => dragEvent("nova-files-dropped", { paths: ["/Users/me/photo.jpg"] }));
    expect(bridge.invoked("files.send")).toHaveLength(0);
    expect(h.toast.info).toHaveBeenCalledWith(
      "Not sent",
      "Your PC is off. Start it and its stream first.",
    );
  });

  it("says why nothing was sent when every dropped item failed", async () => {
    bridge.responses.set("files.send", {
      helper: "ready",
      items: [
        { id: "f-1", name: "Pictures", totalBytes: 0, sentBytes: 0, state: "failed", error: "folder" },
        { id: "f-2", name: "gone.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "notFound" },
      ],
    });
    await mount("/settings");
    await act(async () =>
      dragEvent("nova-files-dropped", { paths: ["/Users/me/Pictures", "/Users/me/gone.bin"] }),
    );
    expect(h.toast.info).toHaveBeenCalledTimes(1);
    expect(h.toast.info).toHaveBeenCalledWith("Not sent", "Folders can't be sent. Zip it first.");
  });

  it("still says it is sending when one file is on its way and another failed", async () => {
    bridge.responses.set("files.send", {
      helper: "ready",
      items: [
        { id: "f-1", name: "Pictures", totalBytes: 0, sentBytes: 0, state: "failed", error: "folder" },
        { id: "f-2", name: "photo.jpg", totalBytes: 10, sentBytes: 0, state: "queued" },
      ],
    });
    await mount("/settings");
    await act(async () =>
      dragEvent("nova-files-dropped", { paths: ["/Users/me/Pictures", "/Users/me/photo.jpg"] }),
    );
    expect(h.toast.info).toHaveBeenCalledTimes(1);
    expect(h.toast.info).toHaveBeenCalledWith("Sending to your PC", "Home shows how far it is.");
  });

  it("does not send while the PC helper is not connected", async () => {
    h.state = makeState("Ready");
    bridge.responses.set("link.status", { available: true, state: "waiting", canSignIn: false });
    await mount();
    await act(async () => dragEvent("nova-files-dropped", { paths: ["/Users/me/photo.jpg"] }));
    expect(bridge.invoked("files.send")).toHaveLength(0);
    expect(h.toast.info).toHaveBeenCalledWith(
      "Not sent",
      "Start your stream first. The PC helper connects about 30 seconds after it starts.",
    );
  });
});
