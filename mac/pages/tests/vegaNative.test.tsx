import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { defaultSettings } from "@/lib/nova/assemble";
import type { NovaState } from "@/lib/nova/mockController";
import type { NovaBridge, VegaState } from "@/bridge/types";
import { defaultVegaSettings } from "@/lib/nova/vegaModel";

const mocks = vi.hoisted(() => ({
  state: null as unknown,
  setSettings: vi.fn(),
  connect: vi.fn(),
  hideStream: vi.fn(),
  openPlans: vi.fn(),
  requestStop: vi.fn(),
  goStart: vi.fn(),
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/nova/useNova")>()),
  useNova: () => mocks.state,
  nova: {
    setSettings: mocks.setSettings,
    connect: mocks.connect,
    hideStream: mocks.hideStream,
    openPlans: mocks.openPlans,
  },
  toast: mocks.toast,
}));
vi.mock("@/lib/nova/sessionActions", () => ({ requestStop: mocks.requestStop, goStart: mocks.goStart }));
vi.mock("@/lib/nova/platform", async (importOriginal) => ({
  ...(await importOriginal<object>()),
  usePlatform: () => true,
}));

import { Vega, VEGA_EVENT } from "@/components/nova/Vega";
import { NativeVega } from "@/components/nova/NativeVega";
import { NativeCommands } from "@/components/nova/NativeCommands";
import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";

const NOW = new Date(2026, 11, 24, 20, 0);
const tick = (ms = 20) => new Promise((resolve) => setTimeout(resolve, ms));

type Patch = Partial<Omit<NovaState, "snapshot">> & { snapshot?: Partial<NovaState["snapshot"]> };
function state(patch: Patch = {}): NovaState {
  return {
    plan: {},
    now: NOW,
    resetAt: new Date(2026, 11, 30, 9, 0),
    remaining: 1287,
    totalMinutes: 2400,
    reserveMinutes: 60,
    projection: { kind: "none" },
    settings: defaultSettings(),
    stream: null,
    heldSec: 0,
    idleSec: 0,
    capsKnown: false,
    caps: { maxFps: 0 },
    launcherVersion: "1.2.3",
    recent: [],
    archive: [],
    demo: false,
    hydrated: true,
    machine: { name: "PC", region: "Unknown", rttMs: 0, ip: "", spec: "" },
    client: { version: "", path: "", hash: "" },
    flags: {},
    recording: null,
    ...patch,
    snapshot: { state: "Idle", queuePosition: null, streamFailure: null, ...patch.snapshot },
  } as unknown as NovaState;
}

function vegaState(enabled: boolean, ready: boolean): VegaState {
  const settings = defaultVegaSettings();
  settings.enabled = enabled;
  if (ready) settings.brain = { service: "s1", model: "m1" };
  return { settings, keys: {}, needsKey: {}, live: {}, shortcut: "⌃⌥Space", ready };
}

type Call = { method: string; payload?: unknown };

function makeBridge(options: {
  vega: VegaState;
  ask?: (payload: { text: string; as: string }) => Promise<unknown> | unknown;
  micOn?: boolean;
  get?: () => Promise<VegaState>;
}): NovaBridge & { calls: Call[] } {
  const calls: Call[] = [];
  return {
    calls,
    async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
      calls.push({ method, payload });
      if (method === "vega.get") {
        return (options.get ? await options.get() : structuredClone(options.vega)) as T;
      }
      if (method === "vega.ask") return (await options.ask?.(payload as { text: string; as: string })) as T;
      if (method === "mic.status") return { on: options.micOn === true, state: options.micOn ? "live" : "off" } as T;
      if (method === "mic.set") {
        const on = Boolean((payload as { on?: boolean } | undefined)?.on);
        return { on, state: on ? "live" : "off" } as T;
      }
      return undefined as T;
    },
    on: () => () => {},
  };
}

const Where = () => {
  const loc = useLocation();
  return <i id="where">{loc.pathname + loc.search}</i>;
};

describe("her panel with the AI helper", () => {
  let root: Root;
  let host: HTMLDivElement;
  const button = (name: string) =>
    [...host.querySelectorAll("button")].find((b) => b.textContent === name || b.getAttribute("aria-label") === name)!;
  const click = (el: Element) => act(async () => (el as HTMLElement).click());
  const typeAndSubmit = async (text: string) => {
    const field = host.querySelector("input")!;
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(field, text);
      field.dispatchEvent(new Event("input", { bubbles: true }));
    });
    await act(async () => {
      host.querySelector("form")!.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
      await tick();
    });
  };
  const render = async (n: NovaState) => {
    mocks.state = n;
    await act(async () => {
      root.render(
        <MemoryRouter>
          <Where />
          <Vega />
        </MemoryRouter>,
      );
      await tick();
    });
  };
  const open = async () => {
    await act(async () => {
      button("Ask Vega").click();
      await tick(30);
    });
  };

  beforeEach(() => {
    vi.clearAllMocks();
    mocks.setSettings.mockResolvedValue(true);
    mocks.requestStop.mockResolvedValue(undefined);
    host = document.body.appendChild(document.createElement("div"));
    root = createRoot(host);
  });
  afterEach(async () => {
    delete (window as unknown as { nova?: unknown }).nova;
    await act(async () => root.unmount());
    host.remove();
  });

  it("says On it while a job is sent, then closes on success", async () => {
    let resolveAsk: ((value: VegaState) => void) | null = null;
    const bridge = makeBridge({
      vega: vegaState(true, true),
      ask: () => new Promise<VegaState>((resolve) => (resolveAsk = resolve)),
    });
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await render(state({ snapshot: { state: "Streaming" } }));
    await open();
    expect(host.querySelector("[role=dialog]")).toBeTruthy();
    const field = host.querySelector("input")!;
    expect(field.placeholder).toBe("Ask me, or tell me what to do on your PC");
    expect(host.textContent).toContain("⌃⌥Space brings me up anywhere");
    expect(button("Open Steam")).toBeTruthy();

    await act(async () => {
      button("Open Steam").click();
      await Promise.resolve();
    });
    expect(host.querySelector("h2")?.textContent).toBe("On it");
    expect(bridge.calls.filter((c) => c.method === "vega.ask")).toEqual([
      { method: "vega.ask", payload: { text: "Open Steam", as: "pc" } },
    ]);

    await act(async () => {
      resolveAsk?.(vegaState(true, true));
      await tick();
    });
    expect(host.querySelector("[role=dialog]")).toBeNull();
  });

  it("sends a hard question as ask and shows an error sentence as her reply", async () => {
    const bridge = makeBridge({
      vega: vegaState(true, true),
      ask: async (payload) => {
        if (payload.as === "ask") throw new Error("Add a service and its key in Antcloud, Settings, Vega.");
        return vegaState(true, true);
      },
    });
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await render(state({ snapshot: { state: "Streaming" } }));
    await open();

    await typeAndSubmit("what is the meaning of life");
    const asks = bridge.calls.filter((c) => c.method === "vega.ask");
    expect(asks[asks.length - 1]?.payload).toEqual({ text: "what is the meaning of life", as: "ask" });
    expect(host.querySelector("[role=dialog]")).toBeTruthy();
    expect(host.textContent).toContain("That didn't work");
    expect(host.textContent).toContain("Add a service and its key in Antcloud, Settings, Vega.");
  });

  it("answers the app's own questions without calling the AI", async () => {
    const bridge = makeBridge({ vega: vegaState(true, true) });
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await render(state({ snapshot: { state: "Streaming" } }));
    await open();
    await typeAndSubmit("how much time do i have left?");
    expect(bridge.calls.some((c) => c.method === "vega.ask")).toBe(false);
    expect(host.textContent).toContain("You can play");
  });

  it("asks for setup in the panel when the helper is off, and opens Settings at Vega", async () => {
    const bridge = makeBridge({ vega: vegaState(false, false) });
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await render(state({ snapshot: { state: "Streaming" } }));
    await open();
    expect(host.querySelector("input")?.placeholder).toBe("Ask me something, or say 1440p");
    expect(host.textContent).not.toContain("⌃⌥Space brings me up anywhere");
    expect(host.textContent).not.toContain("Open Steam");
    await typeAndSubmit("open steam");
    expect(bridge.calls.some((c) => c.method === "vega.ask")).toBe(false);
    expect(host.textContent).toContain("AI service");
    await click(button("Set up Vega"));
    expect(host.querySelector("#where")?.textContent).toBe("/settings?section=vega");
    expect(host.querySelector("[role=dialog]")).toBeNull();
  });

  it("shows the hint and today's placeholder when the helper is on but not ready", async () => {
    const bridge = makeBridge({ vega: vegaState(true, false) });
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await render(state());
    await open();
    expect(host.textContent).toContain("⌃⌥Space brings me up anywhere");
    expect(host.querySelector("input")?.placeholder).toBe("Ask me something, or say 1440p");
    await typeAndSubmit("what is the meaning of life");
    expect(host.textContent).toContain("I don't know that one");
    expect(host.textContent).toContain("Set up Vega");
  });

  it("learns the helper state once each time the panel opens", async () => {
    const bridge = makeBridge({ vega: vegaState(true, true) });
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await render(state());
    await open();
    expect(bridge.calls.filter((c) => c.method === "vega.get")).toHaveLength(1);
    await act(async () => void window.dispatchEvent(new Event(VEGA_EVENT)));
    await act(async () => void window.dispatchEvent(new Event(VEGA_EVENT)));
    expect(bridge.calls.filter((c) => c.method === "vega.get")).toHaveLength(2);
  });
});

describe("window.antcloudVega for the Mac's floating bar", () => {
  let root: Root;
  let host: HTMLDivElement;
  const render = async (n: NovaState, bridge: NovaBridge) => {
    mocks.state = n;
    (window as unknown as { nova: NovaBridge }).nova = bridge;
    await act(async () => {
      root.render(
        <MemoryRouter>
          <Where />
          <NativeVega />
        </MemoryRouter>,
      );
      await tick(30);
    });
  };

  beforeEach(() => {
    vi.clearAllMocks();
    mocks.setSettings.mockResolvedValue(true);
    mocks.requestStop.mockResolvedValue(undefined);
    host = document.body.appendChild(document.createElement("div"));
    root = createRoot(host);
  });
  afterEach(async () => {
    delete (window as unknown as { nova?: unknown }).nova;
    await act(async () => root.unmount());
    host.remove();
  });

  it("is set up while mounted and answers only sure replies", async () => {
    await render(state({ snapshot: { state: "Streaming" } }), makeBridge({ vega: vegaState(true, true) }));
    const bar = window.antcloudVega;
    expect(bar).toBeTruthy();
    const time = bar!.answer("how much time do i have left?");
    expect(time?.title).toContain("You can play");
    expect(Array.isArray(time?.buttons)).toBe(true);
    // Hand-overs and unknown things are not answered by the page.
    expect(bar!.answer("open steam")).toBeNull();
    expect(bar!.answer("what is the meaning of life")).toBeNull();
    expect(bar!.answer("")).toBeNull();
  });

  it("never returns more than two buttons and confirms a ready-made setting with a toast", async () => {
    const bridge = makeBridge({ vega: vegaState(true, true) });
    await render(state({ snapshot: { state: "Streaming" } }), bridge);
    const bar = window.antcloudVega!;
    const picture = bar.answer("my picture is blurry");
    expect(picture).toBeTruthy();
    expect(picture!.buttons.length).toBeLessThanOrEqual(2);
    expect(picture!.buttons).toEqual(["Use 30 Mbps", "Test my internet"]);
    await act(async () => {
      bar.press(0);
      await tick();
    });
    expect(mocks.setSettings).toHaveBeenCalledWith({ bitrateKbps: 30000, preset: "Custom" });
    expect(mocks.toast.ok).toHaveBeenCalledWith("Done: 30 Mbps", "It counts from the next time you connect.");

    await act(async () => {
      bar.press(1);
      await tick();
    });
    expect(host.querySelector("#where")?.textContent).toBe("/speedtest");
  });

  it("asks the stop question rather than stopping the PC by itself", async () => {
    await render(state({ snapshot: { state: "Streaming" } }), makeBridge({ vega: vegaState(true, true) }));
    const bar = window.antcloudVega!;
    const stop = bar.answer("stop the pc");
    expect(stop?.buttons).toEqual(["Stop PC"]);
    await act(async () => {
      bar.press(0);
      await tick();
    });
    // Same code path as her panel: requestStop asks the person when that is set.
    expect(mocks.requestStop).toHaveBeenCalledTimes(1);
  });

  it("presses only a button of the newest answer", async () => {
    await render(state({ snapshot: { state: "Streaming" } }), makeBridge({ vega: vegaState(true, true) }));
    const bar = window.antcloudVega!;
    expect(bar.answer("my picture is blurry")).toBeTruthy();
    expect(bar.answer("what is the meaning of life")).toBeNull();
    await act(async () => {
      bar.press(0);
      await tick();
    });
    expect(mocks.setSettings).not.toHaveBeenCalled();
  });

  it("does not answer for the helper until its state has been read", async () => {
    let release: (value: VegaState) => void = () => {};
    const gate = new Promise<VegaState>((resolve) => {
      release = resolve;
    });
    await render(
      state({ snapshot: { state: "Streaming" } }),
      makeBridge({ vega: vegaState(true, true), get: () => gate }),
    );
    const bar = window.antcloudVega!;
    // Would say "set up Vega" if it trusted the default off state.
    expect(bar.answer("open steam")).toBeNull();
    expect(bar.answer("who are you")).toBeNull();
    // Rules that do not need the helper still answer.
    expect(bar.answer("how much time do i have left?")?.title).toContain("You can play");

    release(vegaState(true, true));
    await act(async () => {
      await tick(30);
    });
    expect(bar.answer("open steam")).toBeNull();
    expect(bar.answer("who are you")?.text).toMatch(/AI service/i);
  });

  it("offers Set up Vega when the helper is off and opens Settings at Vega", async () => {
    await render(state(), makeBridge({ vega: vegaState(false, false) }));
    const bar = window.antcloudVega!;
    const setup = bar.answer("open steam");
    expect(setup?.title).toContain("AI service");
    expect(setup?.buttons).toEqual(["Set up Vega"]);
    await act(async () => {
      bar.press(0);
      await tick();
    });
    expect(host.querySelector("#where")?.textContent).toBe("/settings?section=vega");
    expect(bar.answer("what is the meaning of life")).toBeNull();
  });

  it("removes itself when unmounted", async () => {
    await render(state(), makeBridge({ vega: vegaState(false, false) }));
    expect(window.antcloudVega).toBeTruthy();
    await act(async () => root.unmount());
    expect(window.antcloudVega).toBeUndefined();
  });
});

describe("open-vega-settings from the Mac menu", () => {
  let root: Root;
  let host: HTMLDivElement;

  beforeEach(() => {
    vi.clearAllMocks();
    mocks.state = state();
    (window as unknown as { nova: NovaBridge }).nova = makeBridge({ vega: vegaState(false, false) });
    host = document.body.appendChild(document.createElement("div"));
    root = createRoot(host);
  });
  afterEach(async () => {
    delete (window as unknown as { nova?: unknown }).nova;
    await act(async () => root.unmount());
    host.remove();
  });

  it("opens Settings at Vega even when Settings is open at another section", async () => {
    await act(async () => {
      root.render(
        <MemoryRouter initialEntries={["/settings"]}>
          <NativeCommands />
          <Routes>
            <Route path="/settings" element={<SettingsScreen />} />
            <Route path="/" element={<i id="home" />} />
          </Routes>
        </MemoryRouter>,
      );
      await tick(30);
    });
    const selected = () =>
      [...host.querySelectorAll(".set-rail button")].find((b) => b.getAttribute("data-on") !== null)?.textContent?.trim();
    expect(selected()).toBe("Stream");
    const account = [...host.querySelectorAll(".set-rail button")].find((b) => b.textContent?.trim() === "Account") as HTMLButtonElement;
    await act(async () => {
      account.click();
      await tick(20);
    });
    expect(selected()).toBe("Account");
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "open-vega-settings" }));
      await tick(80);
    });
    expect(selected()).toBe("Vega");
    expect(host.textContent).toContain("Use Vega");

    // Another section, then the command again while Settings is still open.
    const stream = [...host.querySelectorAll(".set-rail button")].find((b) => b.textContent?.trim() === "Stream") as HTMLButtonElement;
    await act(async () => {
      stream.click();
      await tick(20);
    });
    expect(selected()).toBe("Stream");
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "open-vega-settings" }));
      await tick(80);
    });
    expect(selected()).toBe("Vega");
  });
});
