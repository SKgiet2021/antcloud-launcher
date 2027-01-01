import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import type { ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { defaultSettings } from "@/lib/nova/assemble";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import type { GpuInfo, GpuProgram, GpuStatus } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: { setSettings: vi.fn(async (_patch: unknown) => true) },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import {
  GPU_ALWAYS_NOTE,
  GPU_BUSY,
  GPU_CHECKING,
  GPU_COPIED_MS,
  GPU_INSTALL_HELP,
  GPU_LINK_OFF,
  GPU_NO_CARD,
  GPU_NO_PROGRAM,
  GPU_OLD_HELPER,
  GPU_PC_OFF,
  GPU_POLL_MS,
  GPU_PORT_TAKEN,
  GPU_SWITCH_LABEL,
  GPU_SWITCH_LINE,
  GPU_TITLE,
  GpuSettings,
  gpuCardLine,
  gpuFitLine,
  gpuModelsLine,
} from "@/components/nova/screens/GpuSettings";

let bridge: FakeBridge;
let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");
const originalClipboard = Object.getOwnPropertyDescriptor(navigator, "clipboard");
let hidden = false;

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  hidden = false;
  vi.spyOn(document, "hidden", "get").mockImplementation(() => hidden);
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.nova.setSettings.mockReset();
  mocks.nova.setSettings.mockResolvedValue(true);
  mocks.state = makeState(false);
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  delete (window as unknown as { nova?: FakeBridge }).nova;
  vi.restoreAllMocks();
  vi.useRealTimers();
  if (originalPlatform) Object.defineProperty(navigator, "platform", originalPlatform);
  else Reflect.deleteProperty(navigator, "platform");
  if (originalUserAgent) Object.defineProperty(navigator, "userAgent", originalUserAgent);
  else Reflect.deleteProperty(navigator, "userAgent");
  if (originalClipboard) Object.defineProperty(navigator, "clipboard", originalClipboard);
  else Reflect.deleteProperty(navigator, "clipboard");
});

function makeState(gpuShare: boolean): NovaState {
  return {
    ...baseState,
    demo: false,
    hydrated: true,
    snapshot: { ...baseState.snapshot, state: "Streaming" },
    settings: { ...defaultSettings(), gpuShare },
  };
}

async function settle(): Promise<void> {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

async function mount(node: ReactNode = <GpuSettings />): Promise<HTMLDivElement> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(<MemoryRouter>{node}</MemoryRouter>);
  });
  await settle();
  return container;
}

function setMac(mac = true) {
  if (mac) {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
    Object.defineProperty(navigator, "userAgent", {
      configurable: true,
      value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)",
    });
  } else {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    Object.defineProperty(navigator, "userAgent", {
      configurable: true,
      value: "Mozilla/5.0 (Windows NT 10.0; Win64; x64)",
    });
  }
}

async function openSettings(mac = true): Promise<HTMLDivElement> {
  setMac(mac);
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(
      <MemoryRouter initialEntries={["/settings?section=gpu"]}>
        <SettingsScreen />
      </MemoryRouter>,
    );
  });
  await settle();
  return container;
}

function program(over: Partial<GpuProgram> = {}): GpuProgram {
  return {
    id: "ollama",
    name: "Ollama",
    running: true,
    web: false,
    models: [],
    address: "http://127.0.0.1:11434",
    error: null,
    ...over,
  };
}

function gpu(over: Partial<GpuInfo> = {}): GpuInfo {
  return { name: "NVIDIA RTX A4000", memoryMB: 16384, usedMB: 512, busyPercent: 2, ...over };
}

function status(over: Partial<GpuStatus> = {}): GpuStatus {
  return {
    on: true,
    state: "ready",
    busy: false,
    gpus: [gpu()],
    programs: [program()],
    ...over,
  };
}

function setHidden(value: boolean) {
  hidden = value;
  document.dispatchEvent(new Event("visibilitychange"));
}

function clipWith(writeText: (text: string) => Promise<void>) {
  Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText } });
}

describe("gpu helpers", () => {
  it("keeps the graphics card off by default", () => {
    expect(defaultSettings().gpuShare).toBe(false);
  });

  it("names the card and its rounded memory, and invents nothing when empty", () => {
    expect(gpuCardLine([gpu({ name: "NVIDIA RTX A4000", memoryMB: 16384 })])).toBe("NVIDIA RTX A4000, 16 GB");
    expect(gpuCardLine([gpu({ name: "NVIDIA RTX A4000", memoryMB: 24576 })])).toBe("NVIDIA RTX A4000, 24 GB");
    expect(gpuCardLine([gpu({ name: "NVIDIA RTX A4000", memoryMB: 17000 })])).toBe("NVIDIA RTX A4000, 17 GB");
    expect(gpuCardLine([gpu({ name: "NVIDIA RTX A4000", memoryMB: 0 })])).toBe("NVIDIA RTX A4000");
    expect(gpuCardLine([])).toBe(GPU_NO_CARD);
    expect(gpuCardLine([gpu({ name: "  " })])).toBe(GPU_NO_CARD);
    expect(gpuCardLine(null)).toBe(GPU_NO_CARD);
  });

  it("fits models into about 80 % of the memory, for 4 GB and more", () => {
    expect(gpuFitLine([gpu({ memoryMB: 24576 })])).toBe("Fits AI models up to about 19 GB");
    expect(gpuFitLine([gpu({ memoryMB: 16384 })])).toBe("Fits AI models up to about 13 GB");
    expect(gpuFitLine([gpu({ memoryMB: 4096 })])).toBe("Fits AI models up to about 3 GB");
    expect(gpuFitLine([gpu({ memoryMB: 3072 })])).toBeNull();
    expect(gpuFitLine([])).toBeNull();
    expect(gpuFitLine(null)).toBeNull();
  });

  it("lists up to six model names and counts the rest", () => {
    const ten = ["m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "m9", "m10"];
    expect(gpuModelsLine(ten)).toBe("m1, m2, m3, m4, m5, m6 and 4 more");
    expect(gpuModelsLine(["llama3.2:3b", "qwen2.5:7b"])).toBe("llama3.2:3b, qwen2.5:7b");
    expect(gpuModelsLine(["a", "b", "c", "d", "e", "f"])).toBe("a, b, c, d, e, f");
    expect(gpuModelsLine([])).toBeNull();
  });
});

describe("MockHostBridge graphics card", () => {
  it("is off until the setting shares the card, then offers a small example", async () => {
    const mock = new MockSessionController();
    const host = new MockHostBridge(mock);
    const events: GpuStatus[] = [];
    const offEvents = host.on("gpu.changed", (payload) => events.push(payload as GpuStatus));
    const off = await host.invoke<GpuStatus>("gpu.status");
    expect(off.on).toBe(false);
    expect(off.state).toBe("off");
    expect(off.gpus).toEqual([]);
    expect(off.programs).toEqual([]);

    await mock.setSettings({ gpuShare: true });
    expect(events).toHaveLength(1);
    expect(events[0].state).toBe("ready");
    const on = await host.invoke<GpuStatus>("gpu.status");
    expect(on.on).toBe(true);
    expect(on.state).toBe("ready");
    expect(on.gpus.length).toBeGreaterThan(0);
    expect(on.programs.some((p) => p.running && p.address)).toBe(true);
    await expect(host.invoke("gpu.open", { id: "comfyui" })).resolves.toEqual({ ok: true });
    offEvents();
    host.dispose();
    mock.dispose();
  });
});

describe("Settings > PC graphics card", () => {
  it("shows the switch, its explanation and the plan note, without asking while off", async () => {
    vi.useFakeTimers();
    const target = await openSettings();
    expect(target.textContent).toContain(GPU_TITLE);
    expect(target.textContent).toContain(GPU_SWITCH_LINE);
    expect(target.textContent).toContain(GPU_ALWAYS_NOTE);
    const toggle = target.querySelector(
      `button[role="switch"][aria-label="${GPU_SWITCH_LABEL}"]`,
    ) as HTMLButtonElement;
    expect(toggle).toBeTruthy();
    expect(toggle.getAttribute("aria-checked")).toBe("false");
    expect(bridge.invoked("gpu.status")).toHaveLength(0);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_POLL_MS * 3);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(0);

    await act(async () => toggle.click());
    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ gpuShare: true });
    expect(target.textContent).not.toContain(GPU_NO_PROGRAM);
  });

  it("turns the setting off again from the switch", async () => {
    mocks.state = makeState(true);
    bridge.responses.set("gpu.status", status());
    const target = await openSettings();
    const toggle = target.querySelector(
      `button[role="switch"][aria-label="${GPU_SWITCH_LABEL}"]`,
    ) as HTMLButtonElement;
    expect(toggle.getAttribute("aria-checked")).toBe("true");
    await act(async () => toggle.click());
    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ gpuShare: false });
  });

  it("does not show the section on a PC", async () => {
    const target = await openSettings(false);
    expect(target.textContent).not.toContain(GPU_TITLE);
    const rail = [...target.querySelectorAll(".set-rail button")].map((b) => b.textContent?.trim());
    expect(rail).not.toContain("PC graphics card");
    expect(bridge.invoked("gpu.status")).toHaveLength(0);
  });

  it("says why the card cannot be used yet", async () => {
    mocks.state = makeState(true);
    bridge.responses.set("gpu.status", status({ state: "pcOff", gpus: [], programs: [] }));
    const target = await openSettings();
    expect(target.textContent).toContain(GPU_PC_OFF);

    await act(async () => bridge.emit("gpu.changed", status({ state: "linkOff", gpus: [], programs: [] })));
    await settle();
    expect(target.textContent).toContain(GPU_LINK_OFF);
    expect(target.textContent).not.toContain(GPU_PC_OFF);

    await act(async () => bridge.emit("gpu.changed", status({ state: "oldHelper", gpus: [], programs: [] })));
    await settle();
    expect(target.textContent).toContain(GPU_OLD_HELPER);
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
  });
});

describe("GpuSettings when the card is ready", () => {
  beforeEach(() => {
    mocks.state = makeState(true);
  });

  it("names the card, its memory and what fits on it", async () => {
    bridge.responses.set("gpu.status", status({ gpus: [gpu({ name: "NVIDIA RTX A4000", memoryMB: 16384 })] }));
    const target = await mount();
    expect(target.textContent).toContain("NVIDIA RTX A4000, 16 GB");
    expect(target.textContent).toContain("Fits AI models up to about 13 GB");
  });

  it("says it cannot see the card when the PC names none, and skips the fit line", async () => {
    bridge.responses.set("gpu.status", status({ gpus: [], programs: [] }));
    const target = await mount();
    expect(target.textContent).toContain(GPU_NO_CARD);
    expect(target.textContent).not.toContain("Fits AI models");
  });

  it("skips the fit line for a card under 4 GB", async () => {
    bridge.responses.set("gpu.status", status({ gpus: [gpu({ memoryMB: 2048 })] }));
    const target = await mount();
    expect(target.textContent).toContain("NVIDIA RTX A4000, 2 GB");
    expect(target.textContent).not.toContain("Fits AI models");
  });

  it("lists running programs, their addresses and models, and filters idle ones", async () => {
    const models = ["m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "m9", "m10"];
    bridge.responses.set(
      "gpu.status",
      status({
        programs: [
          program({ id: "ollama", name: "Ollama", running: true, models, address: "http://127.0.0.1:11434" }),
          program({ id: "comfyui", name: "ComfyUI", running: true, web: true, models: [], address: "http://127.0.0.1:8188" }),
          program({ id: "jupyter", name: "Jupyter", running: false, web: true, address: "http://127.0.0.1:8888" }),
        ],
      }),
    );
    const target = await mount();
    expect(target.textContent).toContain("Ollama");
    expect(target.textContent).toContain("ComfyUI");
    expect(target.textContent).not.toContain("Jupyter");
    const addresses = [...target.querySelectorAll("code.gpu-address")].map((c) => c.textContent);
    expect(addresses).toEqual(["http://127.0.0.1:11434", "http://127.0.0.1:8188"]);
    expect(target.textContent).toContain("m1, m2, m3, m4, m5, m6 and 4 more");
    expect(target.querySelector('button[aria-label="Open Ollama"]')).toBeNull();
    expect(target.querySelector('button[aria-label="Open ComfyUI"]')).toBeTruthy();
  });

  it("says when no program runs and how to get one, with no link", async () => {
    bridge.responses.set("gpu.status", status({ programs: [] }));
    const target = await mount();
    expect(target.textContent).toContain(GPU_NO_PROGRAM);
    expect(target.textContent).toContain(GPU_INSTALL_HELP);
    expect(target.querySelector(".gpu-body a")).toBeNull();
  });

  it("says when the address on this Mac is taken", async () => {
    bridge.responses.set(
      "gpu.status",
      status({
        programs: [
          program({ id: "ollama", name: "Ollama", address: null, error: "portTaken" }),
        ],
      }),
    );
    const target = await mount();
    expect(target.textContent).toContain("Ollama");
    expect(target.textContent).toContain(GPU_PORT_TAKEN);
    expect(target.querySelector('button[aria-label="Copy Ollama address"]')).toBeNull();
    expect(target.querySelector('button[aria-label="Open Ollama"]')).toBeNull();
    expect(target.querySelector(".gpu-body code.gpu-address")).toBeNull();
  });

  it("says the PC stays on while the card is in use", async () => {
    bridge.responses.set("gpu.status", status({ busy: true }));
    const target = await mount();
    expect(target.textContent).toContain(GPU_BUSY);
  });

  it("copies an address and says Copied for a moment, also for VoiceOver", async () => {
    vi.useFakeTimers();
    const writeText = vi.fn(async (_text: string) => {});
    clipWith(writeText);
    bridge.responses.set("gpu.status", status());
    const target = await mount();
    const copy = target.querySelector('button[aria-label="Copy Ollama address"]') as HTMLButtonElement;
    expect(copy).toBeTruthy();
    expect(copy.textContent?.trim()).toBe("Copy");

    await act(async () => copy.click());
    await settle();
    expect(writeText).toHaveBeenCalledWith("http://127.0.0.1:11434");
    expect(copy.textContent?.trim()).toBe("Copied");
    expect(copy.getAttribute("aria-label")).toBe("Copied");
    const live = target.querySelector(".gpu-sr");
    expect(live?.getAttribute("role")).toBe("status");
    expect(live?.textContent).toBe("Copied");

    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_COPIED_MS);
    });
    expect(copy.textContent?.trim()).toBe("Copy");
    expect(copy.getAttribute("aria-label")).toBe("Copy Ollama address");
    expect(live?.textContent).toBe("");
  });

  it("stays quiet on the button when the clipboard is unavailable", async () => {
    Reflect.deleteProperty(navigator, "clipboard");
    bridge.responses.set("gpu.status", status());
    const target = await mount();
    const copy = target.querySelector('button[aria-label="Copy Ollama address"]') as HTMLButtonElement;
    await act(async () => copy.click());
    await settle();
    expect(mocks.toast.error).toHaveBeenCalledWith("Copy failed", "The clipboard is unavailable.");
    expect(copy.textContent?.trim()).toBe("Copy");
  });

  it("opens a web program through the bridge", async () => {
    bridge.responses.set(
      "gpu.status",
      status({
        programs: [
          program({ id: "ollama", name: "Ollama", web: false }),
          program({ id: "comfyui", name: "ComfyUI", web: true, models: [], address: "http://127.0.0.1:8188" }),
        ],
      }),
    );
    const target = await mount();
    const open = target.querySelector('button[aria-label="Open ComfyUI"]') as HTMLButtonElement;
    expect(open).toBeTruthy();
    await act(async () => open.click());
    await settle();
    expect(bridge.invoked("gpu.open")).toHaveLength(1);
    expect(bridge.lastPayload("gpu.open")).toEqual({ id: "comfyui" });
  });
});

describe("GpuSettings polling", () => {
  it("asks when shown, then every 5 s while visible and on, and stops while hidden", async () => {
    vi.useFakeTimers();
    mocks.state = makeState(true);
    bridge.responses.set("gpu.status", status());
    await mount();
    expect(bridge.invoked("gpu.status")).toHaveLength(1);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_POLL_MS - 1);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(1);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(2);

    await act(async () => setHidden(true));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_POLL_MS * 3);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(2);

    await act(async () => setHidden(false));
    expect(bridge.invoked("gpu.status")).toHaveLength(3);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_POLL_MS);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(4);
  });

  it("takes a pushed change without asking again", async () => {
    mocks.state = makeState(true);
    bridge.responses.set("gpu.status", status());
    const target = await mount();
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
    await act(async () => bridge.emit("gpu.changed", status({ busy: true })));
    await settle();
    expect(target.textContent).toContain(GPU_BUSY);
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
  });

  it("stops asking once the section is left", async () => {
    vi.useFakeTimers();
    mocks.state = makeState(true);
    bridge.responses.set("gpu.status", status());
    await mount();
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
    act(() => root?.unmount());
    root = null;
    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_POLL_MS * 3);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
  });

  it("ignores a late answer after switching off", async () => {
    vi.useFakeTimers();
    mocks.state = makeState(true);
    let resolveStatus: ((value: GpuStatus) => void) | null = null;
    const original = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === "gpu.status") {
        bridge.invokes.push({ method, payload });
        return new Promise<GpuStatus>((resolve) => {
          resolveStatus = resolve;
        });
      }
      return original(method, payload);
    }) as typeof bridge.invoke;
    const target = await mount();
    expect(bridge.invoked("gpu.status")).toHaveLength(1);

    mocks.state = makeState(false);
    await act(async () => {
      root?.render(
        <MemoryRouter>
          <GpuSettings />
        </MemoryRouter>,
      );
    });
    await settle();
    expect(target.textContent).not.toContain("NVIDIA RTX A4000");

    await act(async () => {
      resolveStatus?.(status());
      await Promise.resolve();
    });
    await settle();
    expect(target.textContent).not.toContain("NVIDIA RTX A4000");
    await act(async () => {
      await vi.advanceTimersByTimeAsync(GPU_POLL_MS * 3);
    });
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
  });

  it("ignores a late answer after leaving the section", async () => {
    vi.useFakeTimers();
    mocks.state = makeState(true);
    let resolveStatus: ((value: GpuStatus) => void) | null = null;
    const original = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method === "gpu.status") {
        bridge.invokes.push({ method, payload });
        return new Promise<GpuStatus>((resolve) => {
          resolveStatus = resolve;
        });
      }
      return original(method, payload);
    }) as typeof bridge.invoke;
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    await mount();
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
    act(() => root?.unmount());
    root = null;
    await act(async () => {
      resolveStatus?.(status());
      await Promise.resolve();
    });
    await settle();
    expect(errors).not.toHaveBeenCalled();
    expect(document.body.textContent).not.toContain("NVIDIA RTX A4000");
  });

  it("shows a quiet note while the first answer is still on its way", async () => {
    mocks.state = makeState(true);
    bridge.responses.set("gpu.status", { ok: true });
    const target = await mount();
    expect(target.textContent).toContain(GPU_CHECKING);
    expect(bridge.invoked("gpu.status")).toHaveLength(1);
  });
});
