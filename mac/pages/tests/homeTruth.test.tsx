import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";

const h = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  start: vi.fn(),
  stop: vi.fn(),
  connect: vi.fn(),
  setSettings: vi.fn(),
  enableKeepAlive: vi.fn(),
  toggleKeepAlive: vi.fn(),
  setKeepAlive: vi.fn(),
  requestStop: vi.fn(),
  toastOk: vi.fn(),
  toastError: vi.fn(),
  toastInfo: vi.fn(),
  toastWarn: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", () => ({
  nova: {
    start: h.start,
    stop: h.stop,
    connect: h.connect,
    setSettings: h.setSettings,
    enableKeepAlive: h.enableKeepAlive,
    toggleKeepAlive: h.toggleKeepAlive,
    setKeepAlive: h.setKeepAlive,
  },
  useNova: () => h.state,
  toast: { ok: h.toastOk, error: h.toastError, info: h.toastInfo, warn: h.toastWarn },
}));
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: h.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { DashboardScreen } from "@/components/nova/screens/DashboardScreen";
import { LaunchScreen } from "@/components/nova/screens/LaunchScreen";
import { goStart } from "@/lib/nova/sessionActions";
import { ERRORS } from "@/lib/nova/errors";
import { HistoryScreen } from "@/components/nova/screens/HistoryScreen";
import { CooldownScreen } from "@/components/nova/screens/CooldownScreen";
import { STOP_NOT_SENT } from "@/lib/nova/failureText";

const plan = {
  planName: "Pro",
  isPaid: true,
  leftMinutes: 120,
  totalMinutes: 120,
  usedMinutes: 0,
  accountName: null,
};

const settings = (over: Record<string, unknown> = {}) => ({
  preflight: true,
  recommendProfile: false,
  preset: "Balanced",
  resolution: "P1080",
  fps: 60,
  bitrateKbps: 20000,
  codec: "Auto",
  leaveAction: "Ask",
  ...over,
});

function makeState(over: Record<string, unknown> = {}) {
  return {
    demo: false,
    mode: "host",
    hydrated: true,
    snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false },
    plan,
    totalMinutes: 120,
    remaining: 120,
    reserveMinutes: 12,
    projection: { kind: "none" },
    segments: [],
    recent: [],
    archive: [],
    earlier: { count: 0, minutes: 0 },
    settings: settings(),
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
    ...over,
  };
}

let root: Root | null = null;
let container: HTMLDivElement | null = null;

function render(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  return act(async () => {
    root!.render(node);
  });
}

async function rerender(node: ReactNode) {
  await act(async () => {
    root!.render(node);
  });
}

const buttonByText = (el: HTMLElement, text: string) =>
  [...el.querySelectorAll("button")].find((b) => b.textContent?.trim() === text);

const radiogroup = (el: HTMLElement, label = "When I leave the stream") =>
  el.querySelector(`[role="radiogroup"][aria-label="${label}"]`) as HTMLElement | null;

beforeEach(() => {
  for (const fn of [h.start, h.stop, h.connect, h.setSettings, h.enableKeepAlive, h.toggleKeepAlive, h.setKeepAlive, h.requestStop, h.toastOk, h.toastError, h.toastInfo, h.toastWarn]) {
    fn.mockReset();
  }
  h.start.mockResolvedValue(undefined);
  h.stop.mockResolvedValue(undefined);
  h.connect.mockResolvedValue(undefined);
  h.setSettings.mockResolvedValue(true);
  h.enableKeepAlive.mockResolvedValue(undefined);
  h.requestStop.mockResolvedValue(undefined);
  h.state = makeState();
});

afterEach(() => {
  if (root) act(() => root!.unmount());
  container?.remove();
  root = null;
  container = null;
});

describe("home while the stream opens", () => {
  it("says the PC is on, and never that it is off", async () => {
    h.state = makeState({ snapshot: { state: "Connecting", keepAliveEnabled: false, reconnectOffered: false } });
    await render(
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>,
    );
    const text = container!.textContent ?? "";
    expect(text).toContain("Your PC is on, the stream is opening");
    expect(text).not.toMatch(/PC is off/i);
    expect(container!.querySelector('a[href="/launch"]')).toBeTruthy();
  });
});

describe("leave choice replaces the keep-alive switch", () => {
  it("home shows the saved leaveAction choice under 'When I leave the stream' and saves changes", async () => {
    h.state = makeState({ settings: settings({ leaveAction: "Keep" }) });
    await render(
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>,
    );
    const el = container!;

    expect(el.textContent).not.toContain("Keep alive");
    const group = radiogroup(el);
    expect(group).toBeTruthy();
    expect(el.textContent).toContain("When I leave the stream");
    const buttons = [...group!.querySelectorAll("button")];
    expect(buttons.map((b) => b.textContent?.trim())).toEqual(["Ask", "Keep on", "Stop"]);
    expect(group!.querySelector('[aria-checked="true"]')?.textContent?.trim()).toBe("Keep on");

    await act(async () => {
      buttonByText(group!, "Stop")!.click();
    });
    expect(h.setSettings).toHaveBeenCalledWith({ leaveAction: "Stop" });
    expect(h.toggleKeepAlive).not.toHaveBeenCalled();
    expect(h.setKeepAlive).not.toHaveBeenCalled();
  });

  it("launch preflight shows the leave choice before start and ignites with keepAlive false", async () => {
    h.state = makeState();
    goStart(() => {});
    await render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
    const el = container!;

    const group = radiogroup(el);
    expect(group, "preflight leave choice").toBeTruthy();
    const buttons = [...group!.querySelectorAll("button")];
    expect(buttons.map((b) => b.textContent?.trim())).toEqual(["Ask", "Keep on", "Stop"]);
    expect(group!.querySelector('[aria-checked="true"]')?.textContent?.trim()).toBe("Ask");

    await act(async () => {
      buttonByText(group!, "Keep on")!.click();
    });
    expect(h.setSettings).toHaveBeenCalledWith({ leaveAction: "Keep" });

    expect(h.start).toHaveBeenCalledTimes(1);
    expect(h.start).toHaveBeenCalledWith({ settings: h.state.settings, keepAlive: false });
  });

  it("ready page replaces the keep-alive toggle with a plain enableKeepAlive button", async () => {
    h.state = makeState({ snapshot: { state: "Ready", keepAliveEnabled: false, reconnectOffered: false }, bootStep: 4 });
    await render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
    const el = container!;

    const btn = buttonByText(el, "Keep PC on without opening the stream") as HTMLButtonElement | null;
    expect(btn).toBeTruthy();
    expect(el.querySelector('button[aria-label="Keep the VM running instead of shutting down"]')).toBeNull();
    expect(el.textContent).not.toContain("Keep Alive is on");

    await act(async () => {
      btn!.click();
    });
    expect(h.enableKeepAlive).toHaveBeenCalledTimes(1);
    expect(h.enableKeepAlive).toHaveBeenCalledWith(h.state.settings);
    expect(h.toggleKeepAlive).not.toHaveBeenCalled();
  });
});

describe("starting from home reaches the reconnect page", () => {
  it("navigates to launch, lands on 'Your PC is already running' when reconnect is offered, and never auto-connects", async () => {
    h.state = makeState({ snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false } });
    const app = () => (
      <MemoryRouter initialEntries={["/"]}>
        <Routes>
          <Route path="/" element={<DashboardScreen />} />
          <Route path="/launch" element={<LaunchScreen />} />
        </Routes>
      </MemoryRouter>
    );
    await render(app());

    const startSwitch = container!.querySelector('button[aria-label="Start PC"]') as HTMLButtonElement | null;
    expect(startSwitch, "home start switch").toBeTruthy();
    await act(async () => {
      startSwitch!.click();
    });
    expect(h.start).toHaveBeenCalledWith({ settings: h.state.settings, keepAlive: false });

    h.state = makeState({
      snapshot: { state: "Ready", keepAliveEnabled: false, reconnectOffered: true },
      connectStage: 0,
      bootStep: 4,
      readySecLeft: 30,
    });
    await rerender(app());

    expect(container!.textContent).toContain("Your PC is already running");
    expect(container!.textContent).toContain("Connecting here may disconnect another device that is streaming it.");
    expect(buttonByText(container!, "Connect")).toBeTruthy();
    expect(h.connect).not.toHaveBeenCalled();
  });
});
describe("preflight and boot copy come from host state", () => {
  it("host preflight never claims checks the host did not report", async () => {
    goStart(() => {});
    h.state = makeState({
      settings: settings({ preflight: true }),
      client: { version: "Unknown" },
      capsKnown: false,
      machine: { name: "Host A", region: "India", rttMs: 0, ip: "10.0.0.2", spec: "8 vCPU" },
    });
    await render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
    const text = container!.textContent ?? "";
    expect([...container!.querySelectorAll(".lp-check")].map((row) => row.textContent)).toEqual([
      expect.stringContaining("Plan time"),
    ]);
    expect(text).not.toContain("GB free");
    expect(text).not.toContain("HEVC");
  });

  it("host Connecting does not invent staged progress when the host reports none", async () => {
    h.state = makeState({
      snapshot: { state: "Connecting", keepAliveEnabled: false, reconnectOffered: false },
      connectStage: null,
      bootStep: 3,
    });
    await render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
    const text = container!.textContent ?? "";
    expect(text).toContain("Connecting to your PC");
    expect(text).toContain("This usually takes a few seconds");
    expect(text).not.toContain("Resolving the machine");
    expect(text).not.toContain("Handshake complete");
    expect(text).not.toContain("Client paired");
    expect(text).not.toContain("— ok");
    expect(container!.querySelector(".boot-line[data-done]")).toBeNull();
  });

  it("boot progress follows the controller's bootStep and home does not promise a fixed ready time", async () => {
    h.state = makeState({
      snapshot: { state: "Booting", keepAliveEnabled: false, reconnectOffered: false },
      bootStep: 2,
    });
    await render(
      <MemoryRouter>
        <LaunchScreen />
      </MemoryRouter>,
    );
    const text = container!.textContent ?? "";
    expect(text).toContain("Starting Windows");
    expect(container!.querySelectorAll(".boot-line[data-done]")).toHaveLength(2);
    expect(container!.querySelectorAll(".boot-line[data-active]")).toHaveLength(1);

    h.state = makeState({
      snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false },
      bootStep: 0,
    });
    await rerender(
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>,
    );
    const homeText = container!.textContent ?? "";
    expect(homeText).toContain("Start PC");
    expect(homeText).toContain("1080p, 60 fps, 20 Mbps");
    expect(homeText).not.toContain("40 s");
    expect(homeText).not.toContain("forty seconds");
  });
});
describe("data usage and history report metered data honestly", () => {
  const record = (
    id: string,
    bytesDown: number,
    bytesUp: number,
    over: Record<string, unknown> = {},
  ) => ({
    id,
    start: new Date(2026, 11, 22, 10, 0, 0),
    minutes: 30,
    held: 0,
    ended: "you",
    kind: "stream",
    bytesDown,
    bytesUp,
    settings: null,
    ...over,
  });

  it("history shows down and up per session and totals from recent and archive, with not recorded for 0 bytes", async () => {
    h.state = makeState({
      recent: [record("r1", 5_000_000, 2_000)],
      archive: [record("a1", 0, 0, { start: new Date(2026, 10, 1, 9, 0, 0) })],
    });
    await render(
      <MemoryRouter>
        <HistoryScreen />
      </MemoryRouter>,
    );
    const el = container!;
    const text = el.textContent ?? "";

    expect(text).toContain("everything this PC sent and received");
    const totals = el.querySelector(".totals")?.textContent ?? "";
    expect(totals).toContain("5.00 MB down");
    expect(totals).toContain("2.00 KB up");
    expect(totals).toContain("measured in 1 of 2 sessions");

    const rows = [...el.querySelectorAll(".hist-tbl tbody tr")];
    expect(rows).toHaveLength(2);
    expect(rows[0].textContent).toContain("5.00 MB down");
    expect(rows[0].textContent).toContain("2.00 KB up");
    expect(rows[1].textContent).toContain("Not recorded");
    expect(rows[1].textContent).not.toMatch(/\b0 (MB|KB)/);
  });

  it("the CSV leaves unmeasured data empty instead of writing 0", async () => {
    h.state = makeState({ recent: [record("r1", 0, 0)] });
    const parts: string[] = [];
    vi.stubGlobal("Blob", class { constructor(p: string[]) { parts.push(...p); } });
    const { createObjectURL, revokeObjectURL } = URL;
    Object.assign(URL, { createObjectURL: () => "blob:x", revokeObjectURL: () => undefined });
    try {
      await render(
        <MemoryRouter>
          <HistoryScreen />
        </MemoryRouter>,
      );
      await act(async () => buttonByText(container!, "Export CSV")!.click());
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 5));
      });
    } finally {
      vi.unstubAllGlobals();
      Object.assign(URL, { createObjectURL, revokeObjectURL });
    }
    const [head, row] = parts.join("").split("\n").map((line) => line.split(","));
    for (const name of ["bytes_down", "bytes_up", "bytes_total", "avg_ping_ms", "resolution"]) {
      expect(row[head.indexOf(name)], name).toBe("");
    }
    expect(row[head.indexOf("duration_min")]).toBe("30");
  });

  it("home says the PC may still be on just after a session ended", async () => {
    const page = () => (
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>
    );
    h.state = makeState({ recent: [record("r1", 0, 0, { start: new Date(2026, 11, 23, 11, 58, 30), minutes: 1 })] });
    await render(page());
    expect(container!.textContent).toContain("PC may still be on");

    h.state = makeState({ recent: [record("r1", 0, 0, { start: new Date(2026, 11, 23, 11, 50, 0), minutes: 1 })] });
    await rerender(page());
    expect(container!.textContent).toContain("PC is off");
  });

  it("home does not doubt that the PC is off after a shutdown, or when Antcloud ended the session", async () => {
    const page = () => (
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>
    );
    const justNow = (ended: string) => [record("r1", 0, 0, { start: new Date(2026, 11, 23, 11, 58, 30), minutes: 1, ended })];
    const idle = { state: "Idle", keepAliveEnabled: false, reconnectOffered: false };
    h.state = makeState({ recent: justNow("you"), snapshot: { ...idle, shutDown: true } });
    await render(page());
    expect(container!.textContent).toContain("PC is off");

    for (const ended of ["plan", "reset"]) {
      h.state = makeState({ recent: justNow(ended), snapshot: idle });
      await rerender(page());
      expect(container!.textContent, ended).toContain("PC is off");
    }
    h.state = makeState({ recent: justNow("lost"), snapshot: idle });
    await rerender(page());
    expect(container!.textContent).toContain("PC may still be on");
  });

  it("history adds down and up per session and totals across all records even when a filter is active", async () => {
    h.state = makeState({
      recent: [record("r1", 5_000_000, 2_000_000)],
      archive: [
        record("a1", 3_000_000, 4_000_000, {
          start: new Date(2026, 10, 5, 9, 0, 0),
          ended: "error",
          error: "vmissue",
          avgPingMs: 61,
        }),
        record("old", 0, 0, { start: new Date(2026, 9, 5, 9, 0, 0) }),
      ],
    });
    await render(
      <MemoryRouter>
        <HistoryScreen />
      </MemoryRouter>,
    );
    const el = container!;

    let totals = el.querySelector(".totals")?.textContent ?? "";
    expect(totals).toContain("8.00 MB down");
    expect(totals).toContain("6.00 MB up");

    const headers = [...el.querySelectorAll("thead th")].map((th) => th.textContent?.trim());
    expect(headers).toContain("Data used");
    expect(headers).toContain("Average delay");
    const failed = [...el.querySelectorAll("tbody tr")].find((tr) => tr.textContent?.includes("61 ms"));
    expect(failed?.querySelector(".hist-err")?.textContent).toBe(ERRORS.vmissue.title);
    const rowTexts = [...el.querySelectorAll("tbody tr")].map((tr) => tr.textContent ?? "");
    expect(rowTexts.some((row) => row.includes("5.00 MB down") && row.includes("2.00 MB up"))).toBe(true);
    expect(rowTexts.some((row) => row.includes("3.00 MB down") && row.includes("4.00 MB up"))).toBe(true);
    expect(rowTexts.some((row) => row.includes("Not recorded"))).toBe(true);
    expect(el.querySelector(".hist-tbl")?.textContent ?? "").not.toMatch(/(^|[^.\d])0 (MB|KB)/);

    const problems = [...el.querySelectorAll("button")].find((b) => b.textContent?.trim() === "Problems");
    expect(problems).toBeTruthy();
    await act(async () => {
      problems!.click();
    });
    totals = el.querySelector(".totals")?.textContent ?? "";
    expect(totals).toContain("8.00 MB down");
    expect(totals).toContain("6.00 MB up");
  });

  it("says nothing about an unknown or 9999 renewal date on history, home and cooldown", async () => {
    h.state = makeState({ resetAt: null, recent: [record("r1", 0, 0)] });
    await render(
      <MemoryRouter>
        <HistoryScreen />
      </MemoryRouter>,
    );
    expect(container!.querySelector(".hist-tbl")).toBeTruthy();
    expect(container!.querySelector(".page-foot")?.textContent).toContain("toward your plan. Data is");
    expect(container!.querySelector(".page-foot")?.textContent).not.toContain("Unknown");

    h.state = makeState({ resetAt: new Date(9999, 11, 31), recent: [record("r1", 0, 0)] });
    await rerender(
      <MemoryRouter>
        <HistoryScreen />
      </MemoryRouter>,
    );
    expect(container!.querySelector(".hist-tbl")).toBeTruthy();
    expect(container!.querySelector(".page-foot")?.textContent).toContain("toward your plan. Data is");
    expect(container!.textContent).not.toContain("9999");

    await rerender(
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>,
    );
    expect(container!.textContent).not.toMatch(/resets|not reported|9999/i);

    h.state = makeState({
      resetAt: null,
      snapshot: { state: "Cooldown", keepAliveEnabled: false, reconnectOffered: false },
    });
    await rerender(
      <MemoryRouter>
        <CooldownScreen />
      </MemoryRouter>,
    );
    expect(container!.textContent).not.toMatch(/resets|not reported|9999/i);
    expect(container!.textContent).not.toContain("Unknown");
  });

  it("tells a new account that it has no plan, but not while the plan is still loading", async () => {
    const page = () => (
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>
    );
    const empty = { totalMinutes: 0, reserveMinutes: 0, remaining: 0, resetAt: null };
    h.state = makeState({ ...empty, plan: { planName: "None", totalMinutes: 0, leftMinutes: 0 } });
    await render(page());
    expect(container!.textContent).toContain("No plan yet");
    expect(container!.textContent).toContain("Antcloud website");
    expect(container!.textContent).not.toContain("left of");

    h.state = makeState({ ...empty, plan: null });
    await rerender(page());
    expect(container!.textContent).not.toContain("No plan yet");
  });
});

describe("a stop that did not reach the server", () => {
  it("says so on Home and in its labels", async () => {
    h.state = makeState({
      snapshot: { state: "Cooldown", keepAliveEnabled: false, error: "stopNotSent" },
      cooldownSecLeft: 60,
    });
    await render(
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>,
    );
    expect(container!.querySelector(".fg-status")?.textContent).toBe(STOP_NOT_SENT);
    expect(container!.textContent).toContain("May still be on");
    expect(container!.textContent).not.toContain("Stop not sent");
  });

  it("shows the normal off view on Cooldown once the countdown is over", async () => {
    const page = () => (
      <MemoryRouter>
        <CooldownScreen />
      </MemoryRouter>
    );
    h.state = makeState({
      snapshot: { state: "Cooldown", keepAliveEnabled: false, error: "stopNotSent" },
      cooldownSecLeft: 60,
    });
    await render(page());
    expect(container!.querySelector(".flow-title")?.textContent).toBe("Your PC may still be on");
    expect(container!.querySelector(".cool-note")?.textContent).toBe(STOP_NOT_SENT);

    h.state = makeState({
      snapshot: { state: "Idle", keepAliveEnabled: false, error: "stopNotSent" },
      cooldownSecLeft: 0,
    });
    await rerender(page());
    expect(container!.querySelector(".flow-title")?.textContent).toBe("Your PC is off");
    expect(container!.querySelector(".cool-note")?.textContent).toBe(
      "It saves your disk first. This takes about 90 seconds, then you can start it again.",
    );
    expect(container!.textContent).not.toContain(STOP_NOT_SENT);
  });
});
