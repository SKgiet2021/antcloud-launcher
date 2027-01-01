import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import { MockVegaHost } from "@/bridge/mockVega";
import type {
  NovaBridge,
  VegaModel,
  VegaSettingsPatch,
  VegaState,
} from "@/bridge/types";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, unknown>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, toast: mocks.toast };
});

vi.mock("@/lib/nova/platform", async (importOriginal) => ({
  ...(await importOriginal<object>()),
  usePlatform: () => true,
}));

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { ModelSymbols } from "@/components/nova/ModelSymbols";
import {
  defaultVegaSettings,
  useVega,
  vegaAsk,
  vegaGet,
  vegaSet,
  type VegaApi,
} from "@/lib/nova/vega";

const dialogPrototype = (window.HTMLDialogElement ?? window.HTMLElement).prototype as {
  showModal?: () => void;
  close?: () => void;
};
const originalShowModal = Object.getOwnPropertyDescriptor(dialogPrototype, "showModal");
const originalClose = Object.getOwnPropertyDescriptor(dialogPrototype, "close");

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
let host: MockVegaHost;
let calls: Array<{ method: string; payload?: unknown }>;
let overrides: Map<string, (payload?: unknown) => unknown>;

const tick = (ms = 50) => new Promise((resolve) => setTimeout(resolve, ms));

function makeBridge(): NovaBridge {
  return {
    async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
      calls.push({ method, payload });
      const override = overrides.get(method);
      if (override) return override(payload) as T;
      return host.invoke<T>(method, payload);
    },
    on: () => () => {},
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
    await tick(60);
  });
  return container;
}

function renderStandalone(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  return act(async () => {
    root!.render(node);
    await tick(10);
  });
}

function controlBy(label: string): HTMLInputElement | HTMLSelectElement | HTMLButtonElement {
  const control = [...document.querySelectorAll("button, input, select")].find(
    (element) => element.getAttribute("aria-label") === label,
  );
  expect(control, `control "${label}"`).toBeTruthy();
  return control as HTMLInputElement | HTMLSelectElement | HTMLButtonElement;
}

function maybeControlBy(label: string): Element | null {
  return (
    [...document.querySelectorAll("button, input, select")].find(
      (element) => element.getAttribute("aria-label") === label,
    ) ?? null
  );
}

function buttonBy(label: string): HTMLButtonElement {
  const button = [...document.querySelectorAll("button")].find(
    (candidate) =>
      candidate.getAttribute("aria-label") === label || candidate.textContent?.trim() === label,
  );
  expect(button, `button "${label}"`).toBeTruthy();
  return button as HTMLButtonElement;
}

function railButton(label: string): HTMLButtonElement {
  const button = [...document.querySelectorAll(".set-rail button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );
  expect(button, `rail button "${label}"`).toBeTruthy();
  return button as HTMLButtonElement;
}

function optionByText(group: string, option: string): HTMLButtonElement {
  const groupElement = document.querySelector(`[role="radiogroup"][aria-label="${group}"]`);
  expect(groupElement, `radio group "${group}"`).toBeTruthy();
  const button = [...groupElement!.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === option,
  );
  expect(button, `option "${option}" in "${group}"`).toBeTruthy();
  return button as HTMLButtonElement;
}

function pickerOption(modelId: string): HTMLButtonElement | null {
  return (
    [...document.querySelectorAll<HTMLButtonElement>(".vega-opt")].find(
      (element) => element.dataset.modelId === modelId,
    ) ?? null
  );
}

function agentCards(): HTMLButtonElement[] {
  return [
    ...document.querySelectorAll<HTMLButtonElement>(
      '[role="radiogroup"][aria-labelledby="vega-agent-title"] [role="radio"]',
    ),
  ];
}

function agentCard(title: string): HTMLButtonElement {
  const card = agentCards().find(
    (element) => element.querySelector(".vega-agent-name")?.textContent === title,
  );
  expect(card, `agent card "${title}"`).toBeTruthy();
  return card as HTMLButtonElement;
}

function agentHint(): HTMLElement | null {
  return document.querySelector<HTMLElement>(".vega-agent-hint");
}

function confirmGroup(): HTMLElement | null {
  return document.querySelector<HTMLElement>('[role="radiogroup"][aria-labelledby="vega-confirm-title"]');
}

function confirmCards(): HTMLButtonElement[] {
  return [...document.querySelectorAll<HTMLButtonElement>('[role="radiogroup"][aria-labelledby="vega-confirm-title"] [role="radio"]')];
}

function confirmCard(title: string): HTMLButtonElement {
  const card = confirmCards().find(
    (element) => element.querySelector(".vega-agent-name")?.textContent === title,
  );
  expect(card, `confirm card "${title}"`).toBeTruthy();
  return card as HTMLButtonElement;
}

function buttonsByText(label: string): HTMLButtonElement[] {
  return [...document.querySelectorAll<HTMLButtonElement>("button")].filter(
    (candidate) =>
      candidate.getAttribute("aria-label") === label || candidate.textContent?.trim() === label,
  );
}

async function addVegaService(name: string, address: string, key: string): Promise<string> {
  const added = await host.invoke<VegaState & { added: string }>("vega.addService", {
    name,
    format: "openai",
    address,
    key,
  });
  return added.added;
}

const GOOGLE_ADDRESS = "https://generativelanguage.googleapis.com/v1beta/openai";
const OPENAI_ADDRESS = "https://api.openai.com/v1";

async function click(element: Element | null | undefined, wait = 60) {
  expect(element).toBeTruthy();
  await act(async () => {
    (element as HTMLElement).click();
    await tick(wait);
  });
}

async function type(label: string, value: string) {
  const input = controlBy(label) as HTMLInputElement;
  const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
  await act(async () => {
    setValue.call(input, value);
    input.dispatchEvent(new Event("input", { bubbles: true }));
    await tick(15);
  });
  return input;
}

async function keyDown(element: Element, key: string, shiftKey = false) {
  await act(async () => {
    element.dispatchEvent(
      new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, shiftKey }),
    );
    await tick(40);
  });
}

async function openVega() {
  await render(
    <MemoryRouter>
      <SettingsScreen />
    </MemoryRouter>,
  );
  await click(railButton("Vega"));
  await tick(60);
}

async function hostState(): Promise<VegaState> {
  return host.invoke<VegaState>("vega.get");
}

function setCalls(): VegaSettingsPatch[] {
  return calls
    .filter((call) => call.method === "vega.set")
    .map((call) => (call.payload as { settings: VegaSettingsPatch }).settings);
}

async function addPreset(option: string, key?: string) {
  await click(buttonBy("Add a service"));
  if (option !== "OpenAI") await click(optionByText("Service to add", option));
  if (key !== undefined) await type("Key", key);
  await click(buttonBy("Add"), 150);
  await tick(80);
}

const text = () => document.body.textContent ?? "";

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.state = {
    ...baseState,
    demo: false,
    settings: { ...baseState.settings },
    snapshot: { ...baseState.snapshot },
    schedule: { ...baseState.schedule, days: [...baseState.schedule.days] },
  };
  host = new MockVegaHost();
  calls = [];
  overrides = new Map();
  (window as unknown as { nova?: unknown }).nova = makeBridge();
  Object.defineProperty(dialogPrototype, "showModal", {
    configurable: true,
    writable: true,
    value: function (this: HTMLElement) {
      this.setAttribute("open", "");
    },
  });
  Object.defineProperty(dialogPrototype, "close", {
    configurable: true,
    writable: true,
    value: function (this: HTMLElement) {
      this.removeAttribute("open");
    },
  });
});

afterEach(async () => {
  await cleanupRender();
  delete (window as unknown as { nova?: unknown }).nova;
  if (originalShowModal) Object.defineProperty(dialogPrototype, "showModal", originalShowModal);
  else delete dialogPrototype.showModal;
  if (originalClose) Object.defineProperty(dialogPrototype, "close", originalClose);
  else delete dialogPrototype.close;
});

describe("Settings → Vega", () => {
  it("sits second in the rail, right after Stream", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    const labels = [...document.querySelectorAll(".set-rail button")].map((b) => b.textContent?.trim());
    expect(labels.slice(0, 3)).toEqual(["Stream", "Vega", "Clipboard"]);
  });

  it("shows the head, the services note, the four model rows and what is missing next", async () => {
    await openVega();
    expect(text()).toContain(
      "Vega uses your cloud PC for you. Type or say what you want, and watch it happen.",
    );
    expect(controlBy("Use Vega").getAttribute("aria-checked")).toBe("false");
    expect(text()).toContain("Add a service first.");
    expect(maybeControlBy("Open Vega, ⌃⌥Space")).toBeNull();
    expect(text()).toContain(
      "Where Vega's AI models come from. Add a service you have an account with, and paste its key. A key is a long password from that service's website; it is kept in this Mac's Keychain.",
    );
    expect(text()).toContain("Main model");
    expect(text()).toContain("Looks at your PC and decides each step.");
    expect(text()).toContain("Listening");
    expect(text()).toContain("Turns your words into text.");
    expect(text()).toContain("Answers aloud");
    expect(text()).toContain("Reads answers to you.");
    expect(text()).toContain("Live conversation");
    expect(text()).toContain("Talk with Vega like on a call.");
  });

  it("fetches models once for each service when the page opens", async () => {
    const added = await host.invoke<VegaState & { added: string }>("vega.addService", {
      name: "OpenAI",
      format: "openai",
      address: "https://api.openai.com/v1",
      key: "sk-good-on-open-12345",
    });
    await host.invoke("vega.set", {
      settings: { brain: { service: added.added, model: "gpt-6.2-sol" } },
    });
    await openVega();
    expect(calls.filter((call) => call.method === "vega.get")).toHaveLength(1);
    expect(calls.filter((call) => call.method === "vega.models")).toHaveLength(1);
    expect(text()).toContain("Saved in your Keychain");
    expect(text()).toContain("40 models");
    expect(text()).toContain("gpt-6.2-sol");
    expect(text()).toContain("Sees pictures");
    expect(controlBy("Change main model")).toBeTruthy();
    await click(controlBy("Use Vega"));
    await click(controlBy("Ask before every step"));
    expect(calls.filter((call) => call.method === "vega.models")).toHaveLength(1);
  });

  it("adds a preset service, fetches its models once, picks a main model by itself and never keeps the key", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    for (const label of [
      "OpenAI",
      "Anthropic",
      "Google Gemini",
      "OpenRouter",
      "CommandCode",
      "On this Mac (Ollama)",
      "Other",
    ]) {
      expect(optionByText("Service to add", label)).toBeTruthy();
    }
    expect(maybeControlBy("Address")).toBeNull();
    const keyInput = controlBy("Key") as HTMLInputElement;
    expect(keyInput.type).toBe("password");
    expect(keyInput.getAttribute("autocomplete")).toBe("off");

    const secret = "sk-super-secret-openai-12345";
    await type("Key", secret);
    const addButton = buttonBy("Add");
    await act(async () => {
      addButton.click();
      await tick(5);
    });
    expect(text()).toContain("Getting the models…");

    // The time this takes depends on how busy the computer is, so wait for the last step itself.
    for (let i = 0; i < 100 && !text().includes("Picked for you."); i += 1) await tick(40);
    expect(document.body.innerHTML).not.toContain(secret);
    expect(text()).not.toContain(secret);
    expect(text()).not.toContain("Getting the models…");
    const state = await hostState();
    expect(state.settings.services).toHaveLength(1);
    const service = state.settings.services[0];
    expect(service.name).toBe("OpenAI");
    expect(service.address).toBe("https://api.openai.com/v1");
    expect(JSON.stringify(state)).not.toContain(secret);

    expect(text()).toContain("Saved in your Keychain");
    expect(text()).toContain("40 models");
    expect(text()).toContain("gpt-6.2-sol");
    expect(text()).toContain("Picked for you. Change it any time.");
    expect(state.settings.brain).toEqual({ service: service.id, model: "gpt-6.2-sol" });
    const brainSet = setCalls().find((settings) => "brain" in settings);
    expect(brainSet).toEqual({ brain: { service: service.id, model: "gpt-6.2-sol" } });
    expect(Object.keys(brainSet!).every((key) => key === "brain")).toBe(true);
    expect(text()).toContain("Turn on Use Vega.");

    // Models are fetched once when the service is added, not on every change.
    const modelCalls = () => calls.filter((call) => call.method === "vega.models");
    expect(modelCalls()).toHaveLength(1);
    await click(controlBy("Use Vega"));
    await click(controlBy("Ask before every step"));
    await click(buttonBy("Check again for OpenAI"), 120);
    expect(modelCalls()).toHaveLength(2);
    expect((await hostState()).ready).toBe(true);
    expect(maybeControlBy("Open Vega, ⌃⌥Space")).toBeTruthy();

    const addCall = calls.find((call) => call.method === "vega.addService");
    expect(addCall?.payload).toEqual({
      name: "OpenAI",
      format: "openai",
      address: "https://api.openai.com/v1",
      key: secret,
    });
    // The key is only ever in the add call, never in a state answer or HTML.
    for (const call of calls.filter((item) => item.method !== "vega.addService")) {
      expect(JSON.stringify(call.payload ?? "")).not.toContain(secret);
    }
    expect(document.body.innerHTML).not.toContain(secret);
  });

  it("adds an Other service with a name, its own URL and style, and loads 120 models", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "Other"));
    expect(controlBy("Name")).toBeTruthy();
    const url = controlBy("Base URL") as HTMLInputElement;
    expect(url.placeholder).toBe("https://api.example.com/v1");
    expect(text()).toContain("Most services use OpenAI's style.");
    expect(optionByText("Style", "OpenAI").getAttribute("aria-checked")).toBe("true");
    await click(optionByText("Style", "Anthropic"));
    expect(optionByText("Style", "Anthropic").getAttribute("aria-checked")).toBe("true");
    await click(optionByText("Style", "OpenAI"));

    await type("Name", "My models");
    await type("Base URL", "https://api.example.com/v1");
    await type("Key", "sk-other-good-12345");
    await click(buttonBy("Add"), 150);
    await tick(80);

    expect(text()).toContain("My models");
    expect(text()).toContain("api.example.com");
    expect(text()).toContain("Saved in your Keychain");
    expect(text()).toContain("120 models");
    const state = await hostState();
    expect(state.settings.services[0]).toMatchObject({
      name: "My models",
      format: "openai",
      address: "https://api.example.com/v1",
    });
    expect(state.settings.brain).toEqual({ service: "", model: "" });
    expect(setCalls().some((settings) => "brain" in settings)).toBe(false);
    expect(text()).toContain("Pick a main model.");
    expect(calls.find((call) => call.method === "vega.addService")?.payload).toEqual({
      name: "My models",
      format: "openai",
      address: "https://api.example.com/v1",
      key: "sk-other-good-12345",
    });
  });

  it("adds a model on this Mac without a key and lets its address be changed", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "On this Mac (Ollama)"));
    expect(maybeControlBy("Key")).toBeNull();
    const address = controlBy("Address") as HTMLInputElement;
    expect(address.value).toBe("http://localhost:11434/v1");
    expect(text()).toContain("No key is needed for a model on this Mac.");
    await type("Address", "http://localhost:1234/v1");
    await click(buttonBy("Add"), 150);
    await tick(80);

    const state = await hostState();
    expect(state.settings.services[0]).toMatchObject({
      name: "On this Mac (Ollama)",
      format: "openai",
      address: "http://localhost:1234/v1",
    });
    expect(state.needsKey[state.settings.services[0].id]).toBe(false);
    expect(text()).toContain("No key needed");
    expect(text()).toContain("7 models");
    expect(text()).toContain("Picked for you. Change it any time.");
    expect(state.settings.brain.model).toBe("qwen3-vl:8b");
  });

  it("keeps everything typed when adding fails, and says why", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "Other"));
    await type("Name", "Bad service");
    await type("Base URL", "https://api.example.com/v1");
    await type("Key", "short");
    await click(buttonBy("Add"), 120);
    await tick(60);

    expect(text()).toContain(
      "A key must be 8 to 512 characters long, with only letters, numbers and symbols, and no spaces.",
    );
    expect((controlBy("Name") as HTMLInputElement).value).toBe("Bad service");
    expect((controlBy("Base URL") as HTMLInputElement).value).toBe("https://api.example.com/v1");
    expect((controlBy("Key") as HTMLInputElement).value).toBe("short");
    expect(document.querySelector(".vega-addform")).toBeTruthy();

    // A bad address also fails with the sentence from the app and keeps the text.
    await type("Base URL", "http://example.com/v1");
    await type("Key", "sk-long-enough-12345");
    await click(buttonBy("Add"), 120);
    await tick(60);
    expect(text()).toContain("The address must begin with https://");
    expect((controlBy("Name") as HTMLInputElement).value).toBe("Bad service");
    expect((controlBy("Base URL") as HTMLInputElement).value).toBe("http://example.com/v1");
    expect((controlBy("Key") as HTMLInputElement).value).toBe("sk-long-enough-12345");
    expect((await hostState()).settings.services).toHaveLength(0);
  });

  it("shows a refused key in the row after adding and offers Replace key", async () => {
    await openVega();
    await addPreset("Anthropic", "sk-wrong-key-12345");

    const state = await hostState();
    expect(state.settings.services).toHaveLength(1);
    const id = state.settings.services[0].id;
    expect(state.keys[id]).toBe(true);
    expect(text()).toContain("Saved in your Keychain");
    expect(text()).toContain("The service refused the key. Check that it is complete and try again.");
    expect(buttonBy("Try again for Anthropic")).toBeTruthy();
    expect(buttonBy("Replace key for Anthropic")).toBeTruthy();
    expect(text()).not.toContain("Picked for you.");
    expect(state.settings.brain).toEqual({ service: "", model: "" });
  });

  it("keeps an Other key only for the same origin while editing the Base URL", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "Other"));
    await type("Name", "My service");
    await type("Base URL", "https://a.example/v1");
    const secret = "sk-only-for-a-12345";
    const key = await type("Key", secret);
    await type("Base URL", "https://A.EXAMPLE:443/v2/");
    expect(key.value).toBe(secret);

    await type("Base URL", "https://b.example/v1");
    expect(key.value).toBe("");
    await click(buttonBy("Add"), 150);
    expect(JSON.stringify(calls)).not.toContain(secret);
  });

  it("keeps an Other key entered before the address, until that address changes", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "Other"));
    const key = await type("Key", "sk-typed-first-12345");
    for (const part of ["https://", "https://a.ex", "https://a.example/v1"]) await type("Base URL", part);
    expect(key.value).toBe("sk-typed-first-12345");
    await act(async () => {
      const address = document.querySelector<HTMLInputElement>('[aria-label="Base URL"]')!;
      address.focus();
      address.blur();
    });
    await type("Base URL", "https://b.example/v1");
    expect(key.value).toBe("");
  });

  it("forgets an Other key entered first when a pasted address is replaced by another", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "Other"));
    const key = await type("Key", "sk-typed-first-12345");
    await type("Base URL", "https://a.example/v1");
    expect(key.value).toBe("sk-typed-first-12345");
    await type("Base URL", "https://b.example/v1");
    expect(key.value).toBe("");
  });

  it("clears an Other key on a port, scheme or incomplete address change", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await click(optionByText("Service to add", "Other"));
    for (const next of ["https://localhost:8443/v1", "http://localhost/v1", "https://"]) {
      await type("Base URL", "https://localhost/v1");
      const key = await type("Key", "sk-only-for-https-12345");
      await type("Base URL", next);
      expect(key.value).toBe("");
    }
  });

  it("forgets a typed key when another service is chosen", async () => {
    await openVega();
    await click(buttonBy("Add a service"));
    await type("Key", "sk-only-for-openai");
    await click(optionByText("Service to add", "Anthropic"));
    expect(document.querySelector<HTMLInputElement>('input[aria-label="Key"]')?.value).toBe("");
    await click(buttonBy("Add"), 150);
    expect(JSON.stringify(calls)).not.toContain("sk-only-for-openai");
  });

  it("replaces a key inline, fetches models again and clears the typed key at once", async () => {
    await openVega();
    await addPreset("Anthropic", "sk-wrong-key-12345");
    const before = calls.filter((call) => call.method === "vega.models").length;

    await click(buttonBy("Replace key for Anthropic"));
    const secret = "sk-new-secret-12345678";
    const field = controlBy("Key for Anthropic") as HTMLInputElement;
    expect(field.type).toBe("password");
    expect(field.value).toBe("");
    await type("Key for Anthropic", secret);
    await click(buttonBy("Save key for Anthropic"), 150);
    await tick(80);

    expect(maybeControlBy("Key for Anthropic")).toBeNull();
    expect(document.body.innerHTML).not.toContain(secret);
    expect(JSON.stringify(await hostState())).not.toContain(secret);
    expect(text()).not.toContain("The service refused the key");
    expect(text()).toContain("5 models");
    expect(calls.filter((call) => call.method === "vega.models").length).toBe(before + 1);
    expect(calls.some((call) => call.method === "vega.setKey" && (call.payload as { key?: string }).key === secret)).toBe(true);
    expect(await host.invoke<{ models: VegaModel[] }>("vega.models", { service: (await hostState()).settings.services[0].id })).toBeTruthy();
  });

  it("closes the key row once the key is saved while its models still load", async () => {
    await openVega();
    await addPreset("Anthropic", "sk-wrong-key-12345");
    overrides.set("vega.models", () => new Promise(() => {}));
    await click(buttonBy("Replace key for Anthropic"));
    const secret = "sk-new-secret-12345678";
    await type("Key for Anthropic", secret);
    await click(buttonBy("Save key for Anthropic"), 150);
    await tick(60);
    expect(maybeControlBy("Key for Anthropic")).toBeNull();
    expect(text()).not.toContain("Saving…");
    expect(text()).toContain("Saved in your Keychain");
    expect(calls.some((call) => call.method === "vega.setKey" && (call.payload as { key?: string }).key === secret)).toBe(true);
  });

  it("reads the state again after two changes overlapped", async () => {
    const added = await host.invoke<VegaState & { added: string }>("vega.addService", {
      name: "OpenAI",
      format: "openai",
      address: OPENAI_ADDRESS,
      key: "sk-overlap-key-12345",
    });
    const id = added.added;
    await host.invoke("vega.removeKey", { service: id });
    const api: { current: VegaApi | null } = { current: null };
    function Probe() {
      api.current = useVega();
      return <span>{api.current.state?.keys[id] ? "key" : "no key"}</span>;
    }
    await render(<Probe />);
    overrides.set("vega.setKey", async (payload) => {
      await tick(120);
      return host.invoke("vega.setKey", payload);
    });

    const saving = api.current!.setKey(id, "sk-overlap-key-67890");
    await tick(10);
    await api.current!.publish((settings) => ({ ...settings, everyStep: true }));
    await saving;
    await tick(80);
    expect(api.current!.state?.keys[id]).toBe(true);
    expect(api.current!.state?.settings.everyStep).toBe(true);
  });

  it("clears a test result as soon as the model it was about changes", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-test-12345");
    const serviceId = (await hostState()).settings.services[0].id;

    await click(buttonBy("Test the main model"), 80);
    const result = document.querySelector('.vega-status[data-test-result="brain"]');
    expect(result?.getAttribute("data-tone")).toBe("ok");
    expect(result?.textContent).toBe("It works. The model answered.");

    await click(buttonBy("Change main model"));
    await click(pickerOption("gpt-4o"));
    await tick(80);
    expect(document.querySelector('.vega-status[data-test-result="brain"]')).toBeNull();
    expect((await hostState()).settings.brain).toEqual({ service: serviceId, model: "gpt-4o" });

    await click(buttonBy("Test the main model"), 80);
    expect(document.querySelector('.vega-status[data-test-result="brain"]')).toBeTruthy();
    await click(buttonBy("Replace key for OpenAI"));
    await type("Key for OpenAI", "sk-replaced-key-12345");
    await click(buttonBy("Save key for OpenAI"), 150);
    await tick(80);
    expect(document.querySelector('.vega-status[data-test-result="brain"]')).toBeNull();
  });

  it("shows a failed test sentence beside the button and a passing one when it works", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-for-test-12345");
    await click(buttonBy("Test the main model"), 80);
    expect(document.querySelector('.vega-status[data-test-result="brain"]')?.textContent).toBe(
      "It works. The model answered.",
    );

    // A test that fails says why next to its own button.
    overrides.set("vega.test", async () => ({ ok: false, message: "The service refused the key. Check that it is complete and try again." }));
    await click(buttonBy("Test the main model"), 80);
    const failed = document.querySelector('.vega-status[data-test-result="brain"]');
    expect(failed?.getAttribute("data-tone")).toBe("error");
    expect(failed?.textContent).toBe(
      "The service refused the key. Check that it is complete and try again.",
    );
    expect(buttonBy("Test the main model").textContent).toBe("Test");
  });

  it("opens the picker with focus on search, lists all services, and supports search and chips", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-picker-12345");
    await addPreset("Anthropic", "sk-good-picker-12346");
    const state = await hostState();
    const openai = state.settings.services.find((service) => service.name === "OpenAI")!;
    const anthropic = state.settings.services.find((service) => service.name === "Anthropic")!;

    await click(buttonBy("Change main model"));
    const search = controlBy("Search models") as HTMLInputElement;
    expect(document.activeElement).toBe(search);
    expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBeTruthy();
    expect(document.querySelector('[role="listbox"]')).toBeTruthy();
    expect(text()).toContain("Good for this");
    expect(document.querySelectorAll('[role="option"]').length).toBeGreaterThan(10);
    const names = [...document.querySelectorAll(".vega-opt-service")].map((element) => element.textContent);
    expect(names).toContain("OpenAI");
    expect(names).toContain("Anthropic");
    const suggested = [...document.querySelectorAll(".vega-opt")].find(
      (element) => (element as HTMLElement).dataset.modelId === "gpt-6.2-sol",
    );
    expect(suggested?.textContent).toContain("Suggested");
    expect(suggested?.textContent).toContain("1M");

    // Search narrows the list.
    await type("Search models", "6.2");
    expect(document.querySelectorAll('[role="option"]').length).toBe(1);
    expect(pickerOption("gpt-6.2-sol")).toBeTruthy();
    await type("Search models", "");

    // A chip with a symbol keeps only matching models.
    const imageChip = buttonBy("Sees pictures");
    expect(imageChip.getAttribute("aria-pressed")).toBe("false");
    await click(imageChip);
    expect(imageChip.getAttribute("aria-pressed")).toBe("true");
    expect(document.querySelectorAll(".vega-opt").length).toBeGreaterThan(0);
    expect(pickerOption("gpt-5-preview-x")).toBeNull();
    expect(pickerOption("gpt-4o")).toBeTruthy();

    await click(buttonBy("Live"));
    expect(document.querySelector(".vega-pick-empty")?.textContent).toContain("No models fit this job yet.");
    await click(buttonBy("All"));
    expect(document.querySelectorAll(".vega-opt").length).toBeGreaterThan(10);

    // Others are folded behind a count and can be shown.
    expect(text()).not.toContain("Show 0 others");
    const showOthers = [...document.querySelectorAll("button")].find((button) =>
      /^Show \d+ others$/.test(button.textContent?.trim() ?? ""),
    ) as HTMLButtonElement;
    expect(showOthers).toBeTruthy();
    await click(showOthers);
    expect(document.querySelectorAll('[role="option"]').length).toBeGreaterThan(40);
    expect(openai.id).not.toBe(anthropic.id);
  });

  it("warns before picking a model that can't see pictures, and cannot pick an unusable model", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-warning-12345");
    const serviceId = (await hostState()).settings.services[0].id;
    await click(buttonBy("Change main model"));
    const showOthers = [...document.querySelectorAll("button")].find((button) =>
      /^Show \d+ others$/.test(button.textContent?.trim() ?? ""),
    ) as HTMLButtonElement;
    await click(showOthers);

    const unusable = pickerOption("dall-e-3")!;
    expect(unusable.disabled).toBe(true);
    expect(unusable.getAttribute("aria-disabled")).toBe("true");
    await click(unusable);
    expect(text()).not.toContain("Use it anyway");

    await click(pickerOption("gpt-3.5-turbo"));
    expect(text()).toContain("This model can't see pictures, so it can't see your PC.");
    expect(text()).toContain("Use it anyway");
    expect(setCalls().filter((settings) => "brain" in settings).length).toBe(1);

    await click(buttonBy("Cancel"));
    expect(text()).not.toContain("This model can't see pictures, so it can't see your PC.");
    expect(pickerOption("gpt-3.5-turbo")).toBeTruthy();

    await click(pickerOption("gpt-3.5-turbo"));
    await click(buttonBy("Use it anyway"), 100);
    await tick(80);
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect((await hostState()).settings.brain).toEqual({ service: serviceId, model: "gpt-3.5-turbo" });
    expect(text()).toContain("gpt-3.5-turbo");
    expect(text()).not.toContain("Picked for you.");
  });

  it("uses the other warning sentence for jobs that are not the main model", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-hearing-12345");
    await click(optionByText("Listening", "A model"));
    // It picks the suggested listening model by itself, so the button says Change.
    await click(buttonBy("Change listening model"));
    const showOthers = [...document.querySelectorAll("button")].find((button) =>
      /^Show \d+ others$/.test(button.textContent?.trim() ?? ""),
    ) as HTMLButtonElement;
    await click(showOthers);
    await click(pickerOption("gpt-4o"));
    expect(text()).toContain("This model isn't made for this job.");
    await click(buttonBy("Cancel"));
  });

  it("works by keyboard in the picker: arrows, Enter, Escape and focus return", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-keys-12345");
    const chooser = buttonBy("Change main model");
    await click(chooser);
    const search = controlBy("Search models") as HTMLInputElement;
    expect(document.activeElement).toBe(search);

    await keyDown(search, "ArrowDown");
    const first = document.activeElement as HTMLButtonElement;
    expect(first.getAttribute("role")).toBe("option");
    expect(first.dataset.modelId).toBe("gpt-6.2-sol");
    await keyDown(first, "ArrowDown");
    const second = document.activeElement as HTMLButtonElement;
    expect(second).not.toBe(first);
    expect(second.getAttribute("role")).toBe("option");
    const secondId = second.dataset.modelId!;
    await keyDown(second, "Enter");
    await tick(100);
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect((await hostState()).settings.brain.model).toBe(secondId);
    expect(document.activeElement).toBe(chooser);

    // Escape closes and hands focus back too.
    await click(buttonBy("Change main model"));
    expect(document.activeElement).toBe(controlBy("Search models"));
    await keyDown(document.activeElement!, "Escape");
    await tick(60);
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect(document.activeElement).toBe(buttonBy("Change main model"));
  });

  it("lets the person type a model name, with a service choice when there is more than one", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-typed-12345");
    await addPreset("Anthropic", "sk-good-typed-12346");
    const state = await hostState();
    const anthropic = state.settings.services.find((service) => service.name === "Anthropic")!;
    const openai = state.settings.services.find((service) => service.name === "OpenAI")!;

    await click(buttonBy("Change main model"));
    expect(text()).toContain("Type a name yourself");
    const select = controlBy("Service for the model name") as HTMLSelectElement;
    expect(select.value).toBe(openai.id);
    const setValue = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, "value")!.set!;
    await act(async () => {
      setValue.call(select, anthropic.id);
      select.dispatchEvent(new Event("change", { bubbles: true }));
      await tick(20);
    });
    await type("Model name", "my-own-model");
    await click(buttonBy("Use this name"), 100);
    await tick(80);
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect((await hostState()).settings.brain).toEqual({ service: anthropic.id, model: "my-own-model" });
    expect(text()).toContain("my-own-model");
    expect(text()).toContain("Not sure");
  });

  it("warns when the host ignores the request to stop watching live", async () => {
    await openVega();
    overrides.set("vega.set", hostState);
    await click(controlBy("Watch the screen live"));
    expect(setCalls().at(-1)).toEqual({ watchesLive: false });
    expect(controlBy("Watch the screen live").getAttribute("aria-checked")).toBe("true");
    expect(text()).toContain("Vega can still watch the screen during a talk.");

    overrides.delete("vega.set");
    await click(controlBy("Watch the screen live"));
    expect((await hostState()).settings.watchesLive).toBe(false);
    expect(text()).not.toContain("Vega can still watch the screen during a talk.");
  });

  it("lets two quick changes both survive, sends only the part changed and ignores an older answer", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-quick-12345");
    const before = calls.filter((call) => call.method === "vega.set").length;

    let count = 0;
    overrides.set("vega.set", async (payload) => {
      count += 1;
      const mine = count;
      const answer = await host.invoke<VegaState>("vega.set", payload);
      if (mine === 1) await tick(140);
      else await tick(10);
      return answer;
    });

    const everyStep = controlBy("Ask before every step");
    const remembers = controlBy("Remember how tasks were done");
    await act(async () => {
      everyStep.click();
      remembers.click();
      await tick(260);
    });

    const sent = calls
      .filter((call) => call.method === "vega.set")
      .slice(before)
      .map((call) => (call.payload as { settings: VegaSettingsPatch }).settings);
    expect(sent).toHaveLength(2);
    expect(sent[0]).toEqual({ everyStep: true });
    expect(sent[1]).toEqual({ remembers: false });
    for (const patch of sent) {
      expect("services" in patch).toBe(false);
      expect(Object.keys(patch)).toHaveLength(1);
    }

    // The newer answer was adopted first with remembers false; the older answer
    // that came later must not turn it back on.
    expect(controlBy("Ask before every step").getAttribute("aria-checked")).toBe("true");
    expect(controlBy("Remember how tasks were done").getAttribute("aria-checked")).toBe("false");
    const final = await hostState();
    expect(final.settings.everyStep).toBe(true);
    expect(final.settings.remembers).toBe(false);
  });

  it("removes a service after asking, empties its picks and stops using its models", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-remove-12345");
    await click(buttonBy("Test the main model"), 80);
    expect(document.querySelector('.vega-status[data-test-result="brain"]')).toBeTruthy();

    await click(buttonBy("Remove OpenAI"));
    const dialog = document.querySelector(".nova-confirm-dialog");
    expect(dialog?.textContent).toContain("Remove OpenAI?");
    expect(dialog?.textContent).toContain(
      "Its key is deleted from this Mac, and Vega stops using its models.",
    );
    await click(dialog?.querySelector('[data-action="cancel"]'));
    expect(text()).toContain("Saved in your Keychain");

    await click(buttonBy("Remove OpenAI"));
    const confirm = document.querySelector<HTMLButtonElement>('.nova-confirm-dialog [data-action="confirm"]');
    expect(confirm?.textContent).toBe("Remove");
    await click(confirm, 100);
    await tick(80);

    const state = await hostState();
    expect(state.settings.services).toHaveLength(0);
    expect(state.settings.brain).toEqual({ service: "", model: "" });
    expect(text()).not.toContain("OpenAI");
    expect(text()).not.toContain("40 models");
    expect(text()).toContain("No model yet");
    expect(text()).toContain("Add a service first.");
    expect(document.querySelector('.vega-status[data-test-result="brain"]')).toBeNull();
    expect(text()).not.toContain("Picked for you.");
  });

  it("keeps the live, answers-aloud and listening notes with the service name", async () => {
    await openVega();
    await addPreset("Google Gemini", "sk-good-gemini-12345");
    const state = await hostState();
    const gemini = state.settings.services[0];
    expect(gemini.name).toBe("Google Gemini");
    expect(text()).toContain("8 models");
    expect(text()).toContain("Picked for you. Change it any time.");

    await click(optionByText("Listening", "A model"));
    await click(buttonBy("Choose listening model"));
    // Gemini style is OpenAI, so speech-to-text may not fit, but it can be typed.
    await type("Model name", "gemini-transcribe");
    await click(buttonBy("Use this name"), 100);
    await tick(80);
    expect(text()).toContain("Sound goes to Google Gemini while this is used.");

    await click(optionByText("Answers aloud", "A model"));
    await click(buttonBy("Choose speaking model"));
    await type("Model name", "gemini-voice");
    await click(buttonBy("Use this name"), 100);
    await tick(80);
    expect(text()).toContain("Sound goes to Google Gemini while this is used.");
    expect(controlBy("Voice name")).toBeTruthy();

    await click(optionByText("Live conversation", "On"));
    // Gemini has a suggested live model, so it is picked by itself.
    expect((await hostState()).settings.live).toEqual({
      on: true,
      pick: { service: gemini.id, model: "gemini-4-live" },
      speaker: "",
    });
    await click(buttonBy("Change live model"));
    const live = pickerOption("gemini-4-live");
    expect(live).toBeTruthy();
    expect(live?.textContent).toContain("Live");
    await click(live, 100);
    await tick(80);
    expect((await hostState()).settings.live).toEqual({
      on: true,
      pick: { service: gemini.id, model: "gemini-4-live" },
      speaker: "",
    });
    expect(text()).toContain("Sound from the microphone goes to Google while you talk.");
    expect(controlBy("Live voice name")).toBeTruthy();

    await click(buttonBy("Test live conversation"), 80);
    expect(document.querySelector('.vega-status[data-test-result="live"]')?.textContent).toBe(
      "It works. The live service answered.",
    );
  });

  it("has web search, how it works and the privacy line, with a key that never comes back", async () => {
    await openVega();
    expect(controlBy("Web search").getAttribute("aria-checked")).toBe("false");
    await click(controlBy("Web search"));
    expect((await hostState()).settings.search).toBe(true);
    expect(maybeControlBy("TinyFish key")).toBeTruthy();
    expect(buttonBy("Test web search")).toBeTruthy();
    expect(buttonBy("Test web search").getAttribute("aria-label")).toBe("Test web search");

    const secret = "tf-secret-key-12345678";
    await type("TinyFish key", secret);
    await click(buttonBy("Save TinyFish key"), 100);
    await tick(60);
    expect(document.body.innerHTML).not.toContain(secret);
    expect(text()).toContain("Saved in your Keychain");
    expect((await hostState()).keys.search).toBe(true);
    await click(buttonBy("Test web search"), 80);
    expect(document.querySelector('.vega-status[data-test-result="search"]')?.textContent).toBe(
      "It works. Web search answered.",
    );
    await click(buttonBy("Remove TinyFish key"), 100);
    await tick(60);
    expect(document.querySelector('.vega-status[data-test-result="search"]')).toBeNull();

    expect(controlBy("Ask before every step").getAttribute("aria-checked")).toBe("false");
    expect(controlBy("Remember how tasks were done").getAttribute("aria-checked")).toBe("true");
    expect(text()).toContain(
      "Pictures of the PC's screen go to the service you choose while Vega works. With live talk, pictures of the PC's screen and your voice go to the live voice's company while you talk. With a free Google key, Google may use them to improve its products. Keys stay in this Mac's Keychain. Vega asks before anything that costs money, deletes or sends something.",
    );
    expect(text()).toContain(
      "What Vega learned from past tasks on this Mac, and the routines you taught it, like gaming mode.",
    );
    await click(buttonBy("Forget all"));
    expect(document.querySelector(".nova-confirm-dialog")?.textContent).toContain(
      "and the routines you taught it, like gaming mode",
    );
    await click(document.querySelector(".nova-confirm-dialog [data-action='cancel']"));
    await click(controlBy("Remember how tasks were done"));
    expect((await hostState()).settings.remembers).toBe(false);

    await click(buttonBy("Forget all"));
    const cancel = document.querySelector<HTMLButtonElement>(".nova-confirm-dialog [data-action='cancel']");
    expect(cancel).toBeTruthy();
    await click(cancel);
    expect(calls.some((call) => call.method === "vega.forget")).toBe(false);
    await click(buttonBy("Forget all"));
    const confirm = document.querySelector<HTMLButtonElement>(".nova-confirm-dialog [data-action='confirm']");
    expect(confirm?.textContent).toBe("Forget all");
    await click(confirm, 80);
    await tick(50);
    expect(calls.some((call) => call.method === "vega.forget")).toBe(true);
    expect(mocks.toast.ok).toHaveBeenCalled();
  });

  it("says what to do first, second and third, and leads to the main model when it is not picked", async () => {
    await openVega();
    expect(text()).toContain("First, add a service and its key. Then pick a main model. Then turn on Use Vega.");
    expect(text()).toContain("Add a service first.");
    expect(buttonBy("Add a service")).toBeTruthy();
    expect([...document.querySelectorAll("button")].some((b) => b.textContent?.trim() === "Choose a main model")).toBe(false);

    await click(buttonBy("Add a service"));
    expect(text()).toContain("A long password from your account on that service's website. It stays on this Mac.");
    await click(optionByText("Service to add", "Other"));
    await type("Name", "My models");
    await type("Base URL", "https://api.example.com/v1");
    await type("Key", "sk-other-good-12345");
    await click(buttonBy("Add"), 150);
    await tick(80);

    expect((await hostState()).settings.brain).toEqual({ service: "", model: "" });
    expect(text()).toContain("Pick a main model.");
    expect(document.querySelector('.vega-job[data-job="brain"]')?.hasAttribute("data-next")).toBe(true);
    const lead = buttonBy("Choose a main model");
    await click(lead);
    expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBeTruthy();
    expect(text()).toContain("Main model");
  });

  it("offers Add key while a service has no key and says which key is missing", async () => {
    const added = await host.invoke<VegaState & { added: string }>("vega.addService", {
      name: "OpenAI",
      format: "openai",
      address: "https://api.openai.com/v1",
      key: "sk-good-on-open-12345",
    });
    await host.invoke("vega.set", {
      settings: { brain: { service: added.added, model: "gpt-6.2-sol" } },
    });
    await host.invoke("vega.removeKey", { service: added.added });
    await openVega();
    expect(text()).toContain("Add the key for OpenAI.");
    expect(buttonBy("Add key for OpenAI")).toBeTruthy();
    expect(maybeControlBy("Replace key for OpenAI")).toBeNull();
    await click(buttonBy("Add key for OpenAI"));
    expect(controlBy("Key for OpenAI")).toBeTruthy();
  });

  it("hides the setup steps once Vega is ready", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-ready-12345");
    await click(controlBy("Use Vega"));
    expect((await hostState()).ready).toBe(true);
    expect(text()).not.toContain("First, add a service and its key. Then pick a main model. Then turn on Use Vega.");
    expect(maybeControlBy("Open Vega, ⌃⌥Space")).toBeTruthy();
  });

  it("keeps the web search key and Test rows hidden until the switch is on, and focuses the key field", async () => {
    await openVega();
    expect(maybeControlBy("TinyFish key")).toBeNull();
    expect(maybeControlBy("Test web search")).toBeNull();
    await click(controlBy("Web search"));
    expect(controlBy("TinyFish key")).toBeTruthy();
    expect(document.activeElement?.getAttribute("aria-label")).toBe("TinyFish key");
    expect(buttonBy("Test web search")).toBeTruthy();
    await click(controlBy("Web search"));
    expect(maybeControlBy("TinyFish key")).toBeNull();
    expect(maybeControlBy("Test web search")).toBeNull();
  });

  it("shows the web search key and Test rows when a key is saved, even with the switch off", async () => {
    await host.invoke("vega.setKey", { service: "search", key: "tf-saved-key-12345" });
    await openVega();
    expect(controlBy("Web search").getAttribute("aria-checked")).toBe("false");
    expect(text()).toContain("TinyFish key");
    expect(buttonBy("Replace TinyFish key")).toBeTruthy();
    expect(buttonBy("Test web search")).toBeTruthy();
  });

  it("picks a suggested model by itself for Listening, Answers aloud and Live conversation", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-autopick-12345");
    const openai = (await hostState()).settings.services[0];

    await click(optionByText("Listening", "A model"));
    expect((await hostState()).settings.hearing).toEqual({
      how: "service",
      pick: { service: openai.id, model: "gpt-transcribe" },
    });
    expect(controlBy("Change listening model")).toBeTruthy();
    expect(text()).toContain("Picked for you. Change it any time.");
    expect(text()).toContain("Sound goes to OpenAI while this is used.");

    await click(optionByText("Answers aloud", "A model"));
    const speaking = (await hostState()).settings.speaking;
    expect(speaking.how).toBe("service");
    expect(speaking.pick).toEqual({ service: openai.id, model: "gpt-4o-mini-tts" });
    expect(controlBy("Change speaking model")).toBeTruthy();
    expect(text()).toContain("Sound goes to OpenAI while this is used.");

    await click(optionByText("Live conversation", "On"));
    expect((await hostState()).settings.live).toEqual({
      on: true,
      pick: { service: openai.id, model: "gpt-realtime-2.1" },
      speaker: "",
    });
    expect(controlBy("Change live model")).toBeTruthy();
  });

  it("says in one sentence when no added service has a fitting model", async () => {
    await openVega();
    await click(optionByText("Listening", "A model"));
    expect(text()).toContain("No added service has a fitting model.");
    await addPreset("Anthropic", "sk-good-nofit-12345");

    await click(optionByText("Listening", "A model"));
    expect((await hostState()).settings.hearing.pick).toEqual({ service: "", model: "" });
    expect(text()).toContain("No added service has a fitting model.");
    expect(text()).not.toContain("No model yet");
    expect(buttonBy("Choose listening model")).toBeTruthy();

    await click(optionByText("Answers aloud", "A model"));
    expect((await hostState()).settings.speaking.pick).toEqual({ service: "", model: "" });
    expect(text()).toContain("No added service has a fitting model.");

    await click(optionByText("Live conversation", "On"));
    expect((await hostState()).settings.live.pick).toEqual({ service: "", model: "" });
    expect(buttonBy("Choose live model")).toBeTruthy();
    expect(text()).toContain("No added service has a fitting model.");
  });

  it("lists the newest models first in the picker, with the suggested one on top", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-order-12345");
    await click(buttonBy("Change main model"));
    const ids = [...document.querySelectorAll<HTMLElement>('[role="listbox"][aria-label="Models for Main model"] .vega-opt')].map(
      (element) => element.dataset.modelId,
    );
    expect(ids.slice(0, 4)).toEqual(["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6-luna", "gpt-6-mini"]);
  });

  it("keeps the service name as its own item beside the chosen model and the Change button", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-sibling-12345");
    const control = document.querySelector('.vega-job[data-job="brain"] .vega-job-ctl');
    expect(control).toBeTruthy();
    const children = [...control!.children];
    const service = children.findIndex((element) => element.classList.contains("vega-picked-service"));
    const change = children.findIndex((element) => element.textContent?.trim() === "Change");
    expect(service).toBeGreaterThanOrEqual(0);
    expect(change).toBe(service + 1);
    expect(service === 0 || children[service - 1].classList.contains("vega-picked")).toBe(true);
  });

  it("gives every field and button a name for screen readers", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-names-12345");
    await click(controlBy("Web search"));
    for (const label of [
      "Use Vega",
      "Replace key for OpenAI",
      "Check again for OpenAI",
      "Remove OpenAI",
      "Change main model",
      "Test the main model",
      "Web search",
      "TinyFish key",
      "Test web search",
      "Ask before every step",
      "Remember how tasks were done",
    ]) {
      expect(controlBy(label)).toBeTruthy();
    }
    expect(optionByText("Listening", "This Mac")).toBeTruthy();
    expect(optionByText("Answers aloud", "Off")).toBeTruthy();
    expect(optionByText("Live conversation", "Off")).toBeTruthy();
    for (const button of document.querySelectorAll<HTMLButtonElement>(".vega-settings button")) {
      expect(button.getAttribute("aria-label") || button.textContent?.trim()).toBeTruthy();
    }
  });

  it("keeps the typed voice name when saving it fails", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-voice-12345");
    await click(optionByText("Answers aloud", "A model"));
    const input = controlBy("Voice name") as HTMLInputElement;
    expect(input.value).toBe("alloy");
    overrides.set("vega.set", async () => {
      throw new Error("The voice name was not saved.");
    });
    await type("Voice name", "nova");
    await keyDown(input, "Enter");
    await tick(60);
    expect(text()).toContain("The voice name was not saved.");
    expect(controlBy("Voice name").value).toBe("nova");
  });

  it("keeps letters typed while a field is being saved", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-voice-12345");
    await click(optionByText("Answers aloud", "A model"));
    let finish: () => void = () => {};
    overrides.set("vega.set", (payload) =>
      new Promise((resolve) => {
        finish = async () => resolve(await host.invoke<VegaState>("vega.set", payload));
      }),
    );
    const input = controlBy("Voice name") as HTMLInputElement;
    await type("Voice name", "nova");
    await keyDown(input, "Enter");
    await type("Voice name", "novax");
    await act(async () => {
      finish();
      await tick(60);
    });
    expect(controlBy("Voice name").value).toBe("novax");
  });

  it("shows a web search save error even while web search is off", async () => {
    await openVega();
    overrides.set("vega.set", async () => {
      throw new Error("Web search could not be turned on.");
    });
    await click(controlBy("Web search"));
    await tick(60);
    expect(controlBy("Web search").getAttribute("aria-checked")).toBe("false");
    expect(maybeControlBy("TinyFish key")).toBeNull();
    expect(text()).toContain("Web search could not be turned on.");
  });

  it("disables the other Test buttons while one test runs", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-tests-12345");
    await click(controlBy("Web search"));

    let release: (value: { ok: boolean; message: string }) => void = () => {};
    const gate = new Promise<{ ok: boolean; message: string }>((resolve) => {
      release = resolve;
    });
    overrides.set("vega.test", () => gate);
    await click(buttonBy("Test the main model"), 20);
    expect(buttonBy("Test the main model").disabled).toBe(true);
    expect(buttonBy("Test the main model").textContent).toBe("Testing…");
    expect(buttonBy("Test web search").disabled).toBe(true);
    await act(async () => {
      release({ ok: true, message: "It works. The model answered." });
      await tick(60);
    });
    expect(buttonBy("Test the main model").disabled).toBe(false);
    expect(buttonBy("Test web search").disabled).toBe(false);

    let releaseSearch: (value: { ok: boolean; message: string }) => void = () => {};
    const searchGate = new Promise<{ ok: boolean; message: string }>((resolve) => {
      releaseSearch = resolve;
    });
    overrides.set("vega.test", () => searchGate);
    await click(buttonBy("Test web search"), 20);
    expect(buttonBy("Test the main model").disabled).toBe(true);
    expect(buttonBy("Test web search").disabled).toBe(true);
    await act(async () => {
      releaseSearch({ ok: true, message: "It works. Web search answered." });
      await tick(60);
    });
    expect(buttonBy("Test the main model").disabled).toBe(false);
    expect(buttonBy("Test web search").disabled).toBe(false);
  });

  it("says Getting the models… in the picker while a service's models load", async () => {
    await openVega();
    let release: (value: { models: VegaModel[] }) => void = () => {};
    const gate = new Promise<{ models: VegaModel[] }>((resolve) => {
      release = resolve;
    });
    overrides.set("vega.models", () => gate);
    await click(buttonBy("Add a service"));
    await type("Key", "sk-good-loading-12345");
    await click(buttonBy("Add"), 50);
    await click(buttonBy("Choose a main model"));
    const dialog = document.querySelector('[role="dialog"]')!;
    expect(dialog.textContent).toContain("Getting the models…");
    expect(dialog.textContent).not.toContain("No models fit this job yet.");

    await act(async () => {
      release({
        models: [
          {
            id: "m1",
            name: "Model One",
            kind: "chat",
            takes: ["text", "image"],
            gives: ["text"],
            known: true,
            fits: ["brain"],
            suggested: ["brain"],
          },
        ],
      });
      await tick(80);
    });
    expect(dialog.textContent).toContain("Model One");
    expect(dialog.textContent).not.toContain("Getting the models…");
  });

  it("shows a service's model error in the picker and checks again", async () => {
    await openVega();
    await addPreset("Anthropic", "sk-wrong-key-12345");
    await click(buttonBy("Choose a main model"));
    const dialog = document.querySelector('[role="dialog"]')!;
    expect(dialog.textContent).toContain(
      "The service refused the key. Check that it is complete and try again.",
    );
    expect(dialog.textContent).not.toContain("No models fit this job yet.");
    const retry = [...dialog.querySelectorAll("button")].find(
      (button) => button.textContent?.trim() === "Try again",
    ) as HTMLButtonElement;
    expect(retry).toBeTruthy();
    const before = calls.filter((call) => call.method === "vega.models").length;
    overrides.set("vega.models", async () => ({
      models: [
        {
          id: "m1",
          name: "Model One",
          kind: "chat",
          takes: ["text", "image"],
          gives: ["text"],
          known: true,
          fits: ["brain"],
          suggested: ["brain"],
        },
      ],
    }));
    await click(retry, 80);
    expect(calls.filter((call) => call.method === "vega.models").length).toBe(before + 1);
    expect(dialog.textContent).toContain("Model One");
    expect(dialog.textContent).not.toContain("The service refused the key.");
  });

  it("moves focus to the first other model after Show others", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-focus-12345");
    await click(buttonBy("Change main model"));
    const showOthers = [...document.querySelectorAll("button")].find((button) =>
      /^Show \d+ others$/.test(button.textContent?.trim() ?? ""),
    ) as HTMLButtonElement;
    await click(showOthers);
    const othersList = document.querySelector('[role="listbox"][aria-label="Other models for Main model"]');
    expect(othersList).toBeTruthy();
    const options = [...othersList!.querySelectorAll<HTMLButtonElement>(".vega-opt")];
    expect(options.length).toBeGreaterThan(0);
    const firstEnabled = options.find((option) => !option.disabled)!;
    expect(firstEnabled).toBeTruthy();
    expect(document.activeElement).toBe(firstEnabled);
  });
});

describe("Who does the work", () => {
  it("shows both ways as one radio group with names, descriptions and the typed line", async () => {
    await openVega();
    const heading = document.getElementById("vega-agent-title");
    expect(heading?.textContent).toBe("Who does the work");
    const group = document.querySelector('[role="radiogroup"][aria-labelledby="vega-agent-title"]');
    expect(group).toBeTruthy();
    const cards = agentCards();
    expect(cards).toHaveLength(2);

    const live = agentCard("Google Live only");
    const both = agentCard("Google Live and assistant");
    expect(live.getAttribute("aria-checked")).toBe("true");
    expect(both.getAttribute("aria-checked")).toBe("false");
    expect(live.tabIndex).toBe(0);
    expect(both.tabIndex).toBe(-1);
    expect(live.getAttribute("aria-labelledby")).toBeTruthy();
    expect(document.getElementById(live.getAttribute("aria-labelledby")!)?.textContent).toBe("Google Live only");
    expect(document.getElementById(live.getAttribute("aria-describedby")!)?.textContent).toBe(
      "Fast. The live voice sees your PC and does everything itself. Needs only a Google key.",
    );
    expect(both.querySelector(".vega-agent-desc")?.textContent).toBe(
      "The live voice does the quick things and gives long, hard jobs to your assistant. Slower, but more thorough. Needs a Google key and an assistant model.",
    );
    expect(text()).toContain("What you type to Vega always goes to the assistant.");

    // Near the top, before the Services section.
    const servicesHeading = document.getElementById("vega-services-title");
    expect(
      heading!.compareDocumentPosition(servicesHeading!) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();

    await click(both);
    expect((await hostState()).settings.agent).toBe("both");
    expect(setCalls().at(-1)).toEqual({ agent: "both" });
    expect(agentCard("Google Live and assistant").getAttribute("aria-checked")).toBe("true");
    expect(agentCard("Google Live only").getAttribute("aria-checked")).toBe("false");
    expect(agentCard("Google Live and assistant").tabIndex).toBe(0);

    await click(agentCard("Google Live only"));
    expect((await hostState()).settings.agent).toBe("live");
    expect(setCalls().at(-1)).toEqual({ agent: "live" });
    expect(agentCard("Google Live only").getAttribute("aria-checked")).toBe("true");
  });

  it("moves between the ways with arrow keys, Home and End, and saves the choice", async () => {
    await openVega();
    const live = agentCard("Google Live only");
    await act(async () => {
      live.focus();
      await tick(10);
    });
    expect(document.activeElement).toBe(live);

    await keyDown(live, "ArrowRight");
    expect(document.activeElement).toBe(agentCard("Google Live and assistant"));
    expect((await hostState()).settings.agent).toBe("both");
    expect(agentCard("Google Live and assistant").getAttribute("aria-checked")).toBe("true");
    expect(agentCard("Google Live and assistant").tabIndex).toBe(0);
    expect(agentCard("Google Live only").tabIndex).toBe(-1);

    await keyDown(document.activeElement!, "ArrowLeft");
    expect(document.activeElement).toBe(agentCard("Google Live only"));
    expect((await hostState()).settings.agent).toBe("live");

    await keyDown(document.activeElement!, "ArrowDown");
    expect(document.activeElement).toBe(agentCard("Google Live and assistant"));
    expect((await hostState()).settings.agent).toBe("both");

    await keyDown(document.activeElement!, "ArrowUp");
    expect(document.activeElement).toBe(agentCard("Google Live only"));
    expect((await hostState()).settings.agent).toBe("live");

    await keyDown(document.activeElement!, "End");
    expect(document.activeElement).toBe(agentCard("Google Live and assistant"));
    expect((await hostState()).settings.agent).toBe("both");

    await keyDown(document.activeElement!, "Home");
    expect(document.activeElement).toBe(agentCard("Google Live only"));
    expect((await hostState()).settings.agent).toBe("live");
  });

  it("shows a busy state while saving and keeps the old way when saving fails", async () => {
    await openVega();
    overrides.set("vega.set", async () => {
      throw new Error("Who does the work could not be saved.");
    });
    await click(agentCard("Google Live and assistant"));
    expect(text()).toContain("Who does the work could not be saved.");
    expect(agentCard("Google Live only").getAttribute("aria-checked")).toBe("true");
    expect(agentCard("Google Live and assistant").getAttribute("aria-checked")).toBe("false");
    expect((await hostState()).settings.agent).toBe("live");
    expect(text()).not.toContain("Saving…");

    overrides.delete("vega.set");
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    overrides.set("vega.set", async (payload) => {
      await gate;
      return host.invoke("vega.set", payload);
    });
    await act(async () => {
      agentCard("Google Live and assistant").click();
      await tick(25);
    });
    const group = document.querySelector('[role="radiogroup"][aria-labelledby="vega-agent-title"]');
    expect(group?.getAttribute("aria-busy")).toBe("true");
    expect(agentCard("Google Live and assistant").getAttribute("aria-disabled")).toBe("true");
    expect(agentCard("Google Live only").getAttribute("aria-disabled")).toBe("true");
    expect(text()).toContain("Saving…");

    await act(async () => {
      release();
      await tick(90);
    });
    expect(group?.getAttribute("aria-busy")).toBeNull();
    expect(agentCard("Google Live and assistant").getAttribute("aria-disabled")).toBeNull();
    expect(text()).not.toContain("Saving…");
    expect((await hostState()).settings.agent).toBe("both");
    expect(agentCard("Google Live and assistant").getAttribute("aria-checked")).toBe("true");
  });

  it("says what is missing for the chosen way and offers a way to it on the page", async () => {
    await openVega();
    // Live talk is off, so turn it on from the hint.
    expect(agentHint()?.textContent).toContain("Live conversation is off.");
    await click(buttonBy("Turn on live conversation"));
    expect((await hostState()).settings.live.on).toBe(true);
    expect(agentHint()?.textContent).toContain("No Google live model is picked yet. Add a service first.");
    await click(buttonBy("Add a service"));
    expect(document.querySelector(".vega-addform")).toBeTruthy();
  });

  it("picks the suggested Google live model when live talk is turned on and then has no hint", async () => {
    const id = await addVegaService("Google Gemini", GOOGLE_ADDRESS, "sk-good-gemini-12345");
    await openVega();
    expect(agentHint()?.textContent).toContain("Live conversation is off.");
    await click(buttonBy("Turn on live conversation"), 120);
    await tick(60);
    expect((await hostState()).settings.live).toEqual({
      on: true,
      pick: { service: id, model: "gemini-4-live" },
      speaker: "",
    });
    expect(agentHint()).toBeNull();
  });

  it("says when the live service has no key and opens its key field", async () => {
    const id = await addVegaService("Google Gemini", GOOGLE_ADDRESS, "sk-good-gemini-12345");
    await host.invoke("vega.set", {
      settings: { live: { on: true, pick: { service: id, model: "gemini-4-live" }, speaker: "" } },
    });
    await host.invoke("vega.removeKey", { service: id });
    await openVega();
    expect(agentHint()?.textContent).toContain("There is no key saved for Google Gemini yet.");
    await click(buttonBy("Add the key for Google Gemini"));
    const input = controlBy("Key for Google Gemini") as HTMLInputElement;
    expect(document.activeElement).toBe(input);
  });

  it("explains OpenAI's live voice and that the assistant does the work on the PC", async () => {
    const id = await addVegaService("OpenAI", OPENAI_ADDRESS, "sk-good-openai-12345");
    await host.invoke("vega.set", {
      settings: { live: { on: true, pick: { service: id, model: "gpt-realtime-2.1" }, speaker: "" } },
    });
    await openVega();
    const hint = agentHint();
    expect(hint?.dataset.agentHint).toBe("openai");
    expect(hint?.textContent).toContain("This choice works with Google's live voice.");
    expect(hint?.textContent).toContain("the assistant does the work on the PC");
    await click(buttonBy("Choose a Google live model"));
    expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBeTruthy();
    await click(buttonBy("Close"));

    await click(agentCard("Google Live and assistant"));
    expect(agentHint()?.dataset.agentHint).toBe("openai");
  });

  it('asks for the assistant model and then its key for "both", each with a way to it', async () => {
    const google = await addVegaService("Google Gemini", GOOGLE_ADDRESS, "sk-good-gemini-12345");
    await host.invoke("vega.set", {
      settings: { live: { on: true, pick: { service: google, model: "gemini-4-live" }, speaker: "" } },
    });
    await openVega();
    expect(agentHint()).toBeNull();

    await click(agentCard("Google Live and assistant"));
    expect(agentHint()?.dataset.agentHint).toBe("assistant-model");
    expect(agentHint()?.textContent).toContain("No assistant model is picked yet.");
    await click(buttonBy("Choose an assistant model"));
    expect(document.querySelector('[role="dialog"][aria-modal="true"]')?.textContent).toContain("Main model");
    await click(buttonBy("Close"));

    // A brain model whose service has no key: the hint says which key is missing.
    const openai = await addVegaService("OpenAI", OPENAI_ADDRESS, "sk-good-openai-12345");
    await host.invoke("vega.set", {
      settings: { brain: { service: openai, model: "gpt-6.2-sol" } },
    });
    await host.invoke("vega.removeKey", { service: openai });
    await cleanupRender();
    await openVega();
    expect(agentHint()?.dataset.agentHint).toBe("assistant-key");
    expect(agentHint()?.textContent).toContain("There is no key saved for OpenAI yet.");
    await click(buttonBy("Add the key for OpenAI"));
    expect(document.activeElement).toBe(controlBy("Key for OpenAI"));
  });

  it('has no hint once "both" has a Google live model, its key, an assistant model and its key', async () => {
    const google = await addVegaService("Google Gemini", GOOGLE_ADDRESS, "sk-good-gemini-12345");
    await host.invoke("vega.set", {
      settings: {
        agent: "both",
        live: { on: true, pick: { service: google, model: "gemini-4-live" }, speaker: "" },
        brain: { service: google, model: "gemini-3.8-flash" },
      },
    });
    await openVega();
    expect(agentCard("Google Live and assistant").getAttribute("aria-checked")).toBe("true");
    expect(agentHint()).toBeNull();
  });

  it("keeps the assistant model picker usable with live and says it is for what you type", async () => {
    await openVega();
    await addPreset("OpenAI", "sk-good-typing-12345");
    expect(text()).toContain("Used for what you type to Vega.");
    expect(text()).toContain("The main model answers what you type to Vega.");
    expect(text()).not.toContain("The main model does the work.");

    await click(buttonBy("Change main model"));
    const dialog = document.querySelector('[role="dialog"][aria-modal="true"]');
    expect(dialog?.textContent).toContain("Used for what you type to Vega.");
    await click(pickerOption("gpt-4o"));
    await tick(80);
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect((await hostState()).settings.brain.model).toBe("gpt-4o");

    await click(agentCard("Google Live and assistant"));
    expect(text()).toContain("The main model does the long, hard jobs the live voice hands over.");
    expect(text()).toContain("Your assistant. Looks at your PC and decides each step.");
    await click(buttonBy("Change main model"));
    expect(document.querySelector('[role="dialog"]')?.textContent).not.toContain(
      "Used for what you type to Vega.",
    );
    await click(buttonBy("Close"));
  });

  it("treats an older app that sends no agent as live and saves a choice on top", async () => {
    const raw = await host.invoke<VegaState>("vega.get");
    const oldState = structuredClone(raw) as unknown as { settings: Record<string, unknown> };
    delete oldState.settings.agent;
    overrides.set("vega.get", () => oldState);
    await openVega();
    expect(agentCard("Google Live only").getAttribute("aria-checked")).toBe("true");
    expect(agentCard("Google Live and assistant").getAttribute("aria-checked")).toBe("false");
    expect(agentHint()).toBeTruthy();

    await click(agentCard("Google Live and assistant"));
    expect(setCalls().at(-1)).toEqual({ agent: "both" });
    expect((await hostState()).settings.agent).toBe("both");
  });

  it("reads and writes the agent in the mock host and refuses an unknown value", async () => {
    const bridge = new MockHostBridge(new MockSessionController());
    const initial = await bridge.invoke<VegaState>("vega.get");
    expect(initial.settings.agent).toBe("live");
    const both = await bridge.invoke<VegaState>("vega.set", { settings: { agent: "both", search: true } });
    expect(both.settings.agent).toBe("both");
    expect(both.settings.search).toBe(true);

    await expect(bridge.invoke("vega.set", { settings: { agent: "turbo", search: false } })).rejects.toThrow(
      "Vega could not read that request.",
    );
    const unchanged = await bridge.invoke<VegaState>("vega.get");
    expect(unchanged.settings.agent).toBe("both");
    expect(unchanged.settings.search).toBe(true);
  });
});

describe("How Vega asks", () => {
  const VOICE_NOTE =
    "Anyone the microphone hears can say yes, so use it when you are alone or wear a headset. Paying needs more than a yes: say 'yes, buy it'. What you type is still confirmed with a click.";

  it("shows both ways as one radio group right after Who does the work, with names and descriptions", async () => {
    await openVega();
    const heading = document.getElementById("vega-confirm-title");
    expect(heading?.textContent).toBe("How Vega asks");
    expect(confirmGroup()).toBeTruthy();
    const cards = confirmCards();
    expect(cards).toHaveLength(2);

    const normal = confirmCard("Normal");
    const jarvis = confirmCard("Full Jarvis mode");
    expect(normal.getAttribute("aria-checked")).toBe("true");
    expect(jarvis.getAttribute("aria-checked")).toBe("false");
    expect(normal.tabIndex).toBe(0);
    expect(jarvis.tabIndex).toBe(-1);
    expect(document.getElementById(normal.getAttribute("aria-labelledby")!)?.textContent).toBe("Normal");
    expect(document.getElementById(normal.getAttribute("aria-describedby")!)?.textContent).toBe(
      "Before anything risky, Vega shows you what she will do and waits for your click on Go ahead.",
    );
    expect(document.getElementById(jarvis.getAttribute("aria-labelledby")!)?.textContent).toBe("Full Jarvis mode");
    expect(document.getElementById(jarvis.getAttribute("aria-describedby")!)?.textContent).toBe(
      "No clicking. While you talk to Vega she gets on with it. Before big things, like deleting, sending or paying, she asks out loud and your spoken yes is enough.",
    );
    expect(text()).not.toContain(VOICE_NOTE);

    const agentHeading = document.getElementById("vega-agent-title");
    const servicesHeading = document.getElementById("vega-services-title");
    expect(
      agentHeading!.compareDocumentPosition(heading!) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      heading!.compareDocumentPosition(servicesHeading!) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();

    await click(jarvis);
    expect((await hostState()).settings.confirm).toBe("voice");
    expect(setCalls().at(-1)).toEqual({ confirm: "voice" });
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-checked")).toBe("true");
    expect(confirmCard("Normal").getAttribute("aria-checked")).toBe("false");
    expect(confirmCard("Full Jarvis mode").tabIndex).toBe(0);
    expect(confirmCard("Normal").tabIndex).toBe(-1);
    expect(text()).toContain(VOICE_NOTE);
    // The other switch and the privacy note still fit both ways of asking.
    expect(text()).toContain("Vega asks you before each thing it does on your PC.");
    expect(text()).toContain(
      "Pictures of the PC's screen go to the service you choose while Vega works. With live talk, pictures of the PC's screen and your voice go to the live voice's company while you talk. With a free Google key, Google may use them to improve its products. Keys stay in this Mac's Keychain. Vega asks before anything that costs money, deletes or sends something.",
    );

    await click(confirmCard("Normal"));
    expect((await hostState()).settings.confirm).toBe("click");
    expect(setCalls().at(-1)).toEqual({ confirm: "click" });
    expect(confirmCard("Normal").getAttribute("aria-checked")).toBe("true");
    expect(text()).not.toContain(VOICE_NOTE);
  });

  it("moves between the ways with arrow keys, Home and End, and saves the choice", async () => {
    await openVega();
    const normal = confirmCard("Normal");
    await act(async () => {
      normal.focus();
      await tick(10);
    });
    expect(document.activeElement).toBe(normal);

    await keyDown(normal, "ArrowRight");
    expect(document.activeElement).toBe(confirmCard("Full Jarvis mode"));
    expect((await hostState()).settings.confirm).toBe("voice");
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-checked")).toBe("true");
    expect(confirmCard("Full Jarvis mode").tabIndex).toBe(0);
    expect(confirmCard("Normal").tabIndex).toBe(-1);

    await keyDown(document.activeElement!, "ArrowLeft");
    expect(document.activeElement).toBe(confirmCard("Normal"));
    expect((await hostState()).settings.confirm).toBe("click");

    await keyDown(document.activeElement!, "ArrowDown");
    expect(document.activeElement).toBe(confirmCard("Full Jarvis mode"));
    expect((await hostState()).settings.confirm).toBe("voice");

    await keyDown(document.activeElement!, "ArrowUp");
    expect(document.activeElement).toBe(confirmCard("Normal"));
    expect((await hostState()).settings.confirm).toBe("click");

    await keyDown(document.activeElement!, "End");
    expect(document.activeElement).toBe(confirmCard("Full Jarvis mode"));
    expect((await hostState()).settings.confirm).toBe("voice");

    await keyDown(document.activeElement!, "Home");
    expect(document.activeElement).toBe(confirmCard("Normal"));
    expect((await hostState()).settings.confirm).toBe("click");
  });

  it("shows a busy state while saving and keeps the old way when saving fails", async () => {
    await openVega();
    overrides.set("vega.set", async () => {
      throw new Error("How Vega asks could not be saved.");
    });
    await click(confirmCard("Full Jarvis mode"));
    expect(text()).toContain("How Vega asks could not be saved.");
    expect(confirmCard("Normal").getAttribute("aria-checked")).toBe("true");
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-checked")).toBe("false");
    expect((await hostState()).settings.confirm).toBe("click");
    expect(text()).not.toContain("Saving…");

    overrides.delete("vega.set");
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    overrides.set("vega.set", async (payload) => {
      await gate;
      return host.invoke("vega.set", payload);
    });
    await act(async () => {
      confirmCard("Full Jarvis mode").click();
      await tick(25);
    });
    expect(confirmGroup()?.getAttribute("aria-busy")).toBe("true");
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-disabled")).toBe("true");
    expect(confirmCard("Normal").getAttribute("aria-disabled")).toBe("true");
    expect(text()).toContain("Saving…");

    await act(async () => {
      release();
      await tick(90);
    });
    expect(confirmGroup()?.getAttribute("aria-busy")).toBeNull();
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-disabled")).toBeNull();
    expect(text()).not.toContain("Saving…");
    expect((await hostState()).settings.confirm).toBe("voice");
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-checked")).toBe("true");
  });

  it("shows the live talk hint only once for Jarvis mode and turns live talk on from it", async () => {
    await openVega();
    expect(document.querySelectorAll(".vega-agent-hint")).toHaveLength(1);
    expect(buttonsByText("Turn on live conversation")).toHaveLength(1);

    await click(confirmCard("Full Jarvis mode"));
    expect((await hostState()).settings.confirm).toBe("voice");
    expect(document.querySelectorAll(".vega-agent-hint")).toHaveLength(1);
    expect(agentHint()?.textContent).toContain("Live conversation is off.");
    expect(buttonsByText("Turn on live conversation")).toHaveLength(1);
    expect(text()).toContain(VOICE_NOTE);

    await click(buttonsByText("Turn on live conversation")[0]);
    expect((await hostState()).settings.live.on).toBe(true);
    expect(document.querySelectorAll(".vega-agent-hint")).toHaveLength(1);
    expect(agentHint()?.textContent).toContain("No Google live model is picked yet.");
    expect(buttonsByText("Turn on live conversation")).toHaveLength(0);
  });

  it("has no hint for Jarvis mode once live talk is on with a Google live model", async () => {
    const google = await addVegaService("Google Gemini", GOOGLE_ADDRESS, "sk-good-gemini-12345");
    await host.invoke("vega.set", {
      settings: { live: { on: true, pick: { service: google, model: "gemini-4-live" }, speaker: "" } },
    });
    await openVega();
    expect(agentHint()).toBeNull();
    await click(confirmCard("Full Jarvis mode"));
    expect(agentHint()).toBeNull();
    expect(document.querySelectorAll(".vega-agent-hint")).toHaveLength(0);
    expect(text()).toContain(VOICE_NOTE);
  });

  it("treats an older app that sends no confirm, or an unknown value, as Normal and saves a choice on top", async () => {
    const raw = await host.invoke<VegaState>("vega.get");
    const oldState = structuredClone(raw) as unknown as { settings: Record<string, unknown> };
    delete oldState.settings.confirm;
    overrides.set("vega.get", () => oldState);
    await openVega();
    expect(confirmCard("Normal").getAttribute("aria-checked")).toBe("true");
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-checked")).toBe("false");
    expect(text()).not.toContain(VOICE_NOTE);

    await click(confirmCard("Full Jarvis mode"));
    expect(setCalls().at(-1)).toEqual({ confirm: "voice" });
    expect((await hostState()).settings.confirm).toBe("voice");

    await cleanupRender();
    const unknown = structuredClone(raw) as unknown as { settings: Record<string, unknown> };
    unknown.settings.confirm = "shout";
    overrides.set("vega.get", () => unknown);
    await openVega();
    expect(confirmCard("Normal").getAttribute("aria-checked")).toBe("true");
    expect(confirmCard("Full Jarvis mode").getAttribute("aria-checked")).toBe("false");
    expect(text()).not.toContain(VOICE_NOTE);

    const before = setCalls().length;
    await click(confirmCard("Normal"));
    expect(setCalls()).toHaveLength(before);
    await click(confirmCard("Full Jarvis mode"));
    expect(setCalls().at(-1)).toEqual({ confirm: "voice" });
    expect(text()).toContain(VOICE_NOTE);
  });

  it("reads and writes the confirm in the mock host and refuses an unknown value", async () => {
    const bridge = new MockHostBridge(new MockSessionController());
    const initial = await bridge.invoke<VegaState>("vega.get");
    expect(initial.settings.confirm).toBe("click");
    const voice = await bridge.invoke<VegaState>("vega.set", { settings: { confirm: "voice", search: true } });
    expect(voice.settings.confirm).toBe("voice");
    expect(voice.settings.search).toBe(true);

    await expect(
      bridge.invoke("vega.set", { settings: { confirm: "shout", search: false } }),
    ).rejects.toThrow("Vega could not read that request.");
    const unchanged = await bridge.invoke<VegaState>("vega.get");
    expect(unchanged.settings.confirm).toBe("voice");
    expect(unchanged.settings.search).toBe(true);
  });
});

describe("ModelSymbols", () => {
  function model(patch: Partial<VegaModel>): VegaModel {
    return {
      id: "m",
      name: "m",
      kind: "chat",
      takes: ["text"],
      gives: ["text"],
      known: true,
      fits: [],
      suggested: [],
      ...patch,
    };
  }

  it("shows one type badge for each kind and a word for what the model does", async () => {
    const cases: Array<[VegaModel, string]> = [
      [model({ kind: "live", takes: ["text", "audio"], gives: ["text", "audio"] }), "Live"],
      [model({ kind: "hears", takes: ["audio"], gives: ["text"] }), "Listens"],
      [model({ kind: "speaks", takes: ["text"], gives: ["audio"] }), "Speaks"],
      [
        model({ kind: "chat", takes: ["text", "image", "audio", "video"], gives: ["text"] }),
        "Multi-purpose",
      ],
      [model({ kind: "chat", takes: ["text", "image"], gives: ["text"] }), "Sees pictures"],
      [model({ kind: "chat", takes: ["text"], gives: ["text"] }), "Text"],
      [model({ kind: "other", takes: ["text"], gives: ["image"] }), "Not usable"],
    ];
    for (const [item, word] of cases) {
      await cleanupRender();
      await renderStandalone(<ModelSymbols model={item} />);
      expect(document.querySelector(".vega-badge")?.textContent, word).toBe(word);
      const icons = [...document.querySelectorAll(".vega-symbols svg")];
      for (const icon of icons) {
        expect(icon.querySelector("title")?.textContent).toBeTruthy();
        expect(icon.getAttribute("aria-label")).toBeTruthy();
      }
    }
  });

  it("marks what a multi-purpose model does with named icons", async () => {
    await renderStandalone(
      <ModelSymbols
        model={model({
          kind: "chat",
          takes: ["text", "image", "audio", "video", "file"],
          gives: ["text", "audio", "image"],
        })}
      />,
    );
    const labels = [...document.querySelectorAll(".vega-symbols svg")].map((icon) =>
      icon.getAttribute("aria-label"),
    );
    expect(labels).toEqual([
      "Text",
      "Sees pictures",
      "Hears sound",
      "Watches video",
      "Reads files",
      "Speaks",
      "Makes pictures",
    ]);
    const titles = [...document.querySelectorAll(".vega-symbols svg title")].map((title) => title.textContent);
    expect(titles).toEqual(labels);
  });

  it("says Not sure with a title when the service did not say what the model can do", async () => {
    await renderStandalone(<ModelSymbols model={model({ known: false })} />);
    const badge = document.querySelector(".vega-badge")!;
    expect(badge.textContent).toBe("Not sure");
    expect(badge.getAttribute("title")).toBe(
      "This service doesn't say what the model can do. Try it with Test.",
    );
  });
});

describe("Vega mock host and bridge", () => {
  it("starts empty and answers every call with believable models and never a key", async () => {
    const bridge = new MockHostBridge(new MockSessionController());
    const initial = await bridge.invoke<VegaState>("vega.get");
    expect(initial.shortcut).toBe("⌃⌥Space");
    expect(initial.ready).toBe(false);
    expect(initial.keys).toEqual({ search: false });
    expect(initial.needsKey).toEqual({ search: true });
    expect(initial.live).toEqual({});
    expect(initial.settings).toEqual(defaultVegaSettings());

    const key = "sk-bridge-secret-12345";
    const added = await bridge.invoke<VegaState & { added: string }>("vega.addService", {
      name: "OpenAI",
      format: "openai",
      address: "https://api.openai.com/v1",
      key,
    });
    const id = added.added;
    expect(typeof id).toBe("string");
    expect(id.length).toBeGreaterThan(0);
    expect(added.settings.services).toEqual([
      { id, name: "OpenAI", format: "openai", address: "https://api.openai.com/v1" },
    ]);
    expect(added.keys[id]).toBe(true);
    expect(added.live[id]).toBe("openai");
    expect(added.ready).toBe(false);
    expect(JSON.stringify(added)).not.toContain(key);

    const models = await bridge.invoke<{ models: VegaModel[] }>("vega.models", { service: id });
    expect(models.models).toHaveLength(40);
    expect(models.models.map((model) => model.id)).toContain("gpt-4o");
    expect(models.models.find((model) => model.id === "gpt-6.2-sol")?.suggested).toEqual(["brain"]);
    expect(models.models.find((model) => model.id === "gpt-transcribe")?.suggested).toEqual(["hearing"]);
    expect(models.models.find((model) => model.id === "gpt-realtime-2.1")?.kind).toBe("live");
    expect(models.models.find((model) => model.id === "dall-e-3")?.kind).toBe("other");
    expect(new Set(models.models.map((model) => model.kind))).toEqual(
      new Set(["chat", "live", "hears", "speaks", "other"]),
    );
    const kinds = models.models.map((model) => model.kind);
    expect(kinds).toContain("chat");
    expect(kinds).toContain("live");
    expect(kinds).toContain("hears");
    expect(kinds).toContain("speaks");
    expect(kinds).toContain("other");

    const before = await bridge.invoke<VegaState>("vega.set", {
      settings: { enabled: true, brain: { service: id, model: "gpt-6.2-sol" } },
    });
    expect(before.ready).toBe(true);
    expect(before.settings.brain.model).toBe("gpt-6.2-sol");
    const withKey = await bridge.invoke<VegaState>("vega.setKey", { service: id, key });
    expect(withKey.keys[id]).toBe(true);
    expect(withKey.ready).toBe(true);
    expect(JSON.stringify(withKey)).not.toContain(key);

    const tested = await bridge.invoke<{ ok: boolean; message: string }>("vega.test", { job: "brain" });
    expect(tested).toEqual({ ok: true, message: "It works. The model answered." });

    // Only the changed top-level parts may be sent.
    const partial = await bridge.invoke<VegaState>("vega.set", { settings: { search: true } });
    expect(partial.settings.search).toBe(true);
    expect(partial.settings.enabled).toBe(true);
    await expect(bridge.invoke("vega.set", { settings: { services: [] } })).rejects.toThrow(
      "Vega can't do that.",
    );
    await expect(bridge.invoke("vega.set", { settings: { brain: { service: "nope", model: "x" } } })).rejects.toThrow(
      "That service isn't there any more.",
    );

    await currentRemoveKeyChecks(bridge, id, key);

    const removed = await bridge.invoke<VegaState>("vega.removeService", { service: id });
    expect(removed.settings.services).toHaveLength(0);
    expect(removed.settings.brain).toEqual({ service: "", model: "" });
    expect(removed.keys[id]).toBeUndefined();

    // A wrong key: adding works, fetching the models is refused with a sentence.
    const wrong = await bridge.invoke<VegaState & { added: string }>("vega.addService", {
      name: "Wrong",
      format: "openai",
      address: "https://api.openai.com/v1",
      key: "sk-wrong-key-12345",
    });
    await expect(bridge.invoke("vega.models", { service: wrong.added })).rejects.toThrow(
      "The service refused the key. Check that it is complete and try again.",
    );
    const wrongTest = await bridge.invoke<VegaState>("vega.set", {
      settings: { brain: { service: wrong.added, model: "gpt-4o" } },
    });
    expect(wrongTest.settings.brain.model).toBe("gpt-4o");
    const wrongAnswer = await bridge.invoke<{ ok: boolean; message: string }>("vega.test", { job: "brain" });
    expect(wrongAnswer).toEqual({
      ok: false,
      message: "The service refused the key. Check that it is complete and try again.",
    });
  });

  async function currentRemoveKeyChecks(bridge: MockHostBridge, id: string, key: string) {
    const removedKey = await bridge.invoke<VegaState>("vega.removeKey", { service: id });
    expect(removedKey.keys[id]).toBe(false);
    await expect(bridge.invoke("vega.models", { service: id })).rejects.toThrow("Add a key for this service first.");
    await expect(bridge.invoke("vega.setKey", { service: id, key: "short" })).rejects.toThrow(/8 to 512 characters/);
    const set = await bridge.invoke<VegaState>("vega.setKey", { service: id, key });
    expect(set.keys[id]).toBe(true);
    const search = await bridge.invoke<VegaState>("vega.setKey", { service: "search", key: "tf-bridge-123456" });
    expect(search.keys.search).toBe(true);
    const searchTest = await bridge.invoke<{ ok: boolean; message: string }>("vega.test", { job: "search" });
    expect(searchTest).toEqual({ ok: true, message: "It works. Web search answered." });
    expect((await bridge.invoke<VegaState>("vega.removeKey", { service: "search" })).keys.search).toBe(false);
  }

  it("offers a few Google models with live ones and 120 generated ones for Other", async () => {
    const bridge = new MockHostBridge(new MockSessionController());
    const google = await bridge.invoke<VegaState & { added: string }>("vega.addService", {
      name: "Google Gemini",
      format: "openai",
      address: "https://generativelanguage.googleapis.com/v1beta/openai",
      key: "sk-google-good-12345",
    });
    expect(google.live[google.added]).toBe("gemini");
    const googleModels = (await bridge.invoke<{ models: VegaModel[] }>("vega.models", { service: google.added })).models;
    expect(googleModels.length).toBeGreaterThanOrEqual(6);
    const live = googleModels.find((model) => model.id === "gemini-4-live");
    expect(live?.kind).toBe("live");
    expect(live?.suggested).toEqual(["live"]);
    expect(live?.fits).toContain("live");

    const other = await bridge.invoke<VegaState & { added: string }>("vega.addService", {
      name: "Other",
      format: "openai",
      address: "https://api.example.com/v1",
      key: "sk-other-good-12345",
    });
    const otherModels = (await bridge.invoke<{ models: VegaModel[] }>("vega.models", { service: other.added })).models;
    expect(otherModels).toHaveLength(120);
    for (const kind of ["chat", "hears", "speaks", "live", "other"]) {
      expect(otherModels.some((model) => model.kind === kind), kind).toBe(true);
    }
    expect(new Set(otherModels.map((model) => model.id)).size).toBe(120);

    const local = await bridge.invoke<VegaState & { added: string }>("vega.addService", {
      name: "On this Mac (Ollama)",
      format: "openai",
      address: "http://localhost:11434/v1",
      key: "",
    });
    expect(local.needsKey[local.added]).toBe(false);
    const localModels = (await bridge.invoke<{ models: VegaModel[] }>("vega.models", { service: local.added })).models;
    expect(localModels.map((model) => model.id)).toContain("qwen3-vl:8b");
    expect(localModels.find((model) => model.id === "qwen3-vl:8b")?.suggested).toEqual(["brain"]);

    await expect(
      bridge.invoke("vega.addService", {
        name: "No key",
        format: "openai",
        address: "https://api.no-key.example.com/v1",
        key: "",
      }),
    ).rejects.toThrow("Add a key for this service.");
    await expect(
      bridge.invoke("vega.addService", {
        name: "Bad",
        format: "openai",
        address: "http://example.com/v1",
        key: "sk-good-enough-123",
      }),
    ).rejects.toThrow("The address must begin with https://");
  });

  it("hands vega.ask to the mock host with the text and what it should become", async () => {
    const bridge = new MockHostBridge(new MockSessionController());
    await expect(bridge.invoke("vega.ask", { text: "open steam", as: "pc" })).rejects.toThrow(
      "Add a service and its key in Antcloud, Settings, Vega.",
    );
    const added = await bridge.invoke<VegaState & { added: string }>("vega.addService", {
      name: "OpenAI",
      format: "openai",
      address: "https://api.openai.com/v1",
      key: "sk-ask-good-12345",
    });
    await bridge.invoke("vega.set", {
      settings: { enabled: true, brain: { service: added.added, model: "gpt-6.2-sol" } },
    });
    const asked = await bridge.invoke<VegaState>("vega.ask", { text: "open steam", as: "pc" });
    expect(asked.ready).toBe(true);
    const askAgain = await bridge.invoke<VegaState>("vega.ask", { text: "what is the meaning of life", as: "ask" });
    expect(askAgain.ready).toBe(true);
    await expect(bridge.invoke("vega.ask", { text: "   ", as: "pc" })).rejects.toThrow("Vega could not read that request.");
    await expect(bridge.invoke("vega.ask", { text: "hi", as: "other" })).rejects.toThrow("Vega could not read that request.");
  });

  it("works in a browser preview when window.nova is missing", async () => {
    delete (window as unknown as { nova?: unknown }).nova;
    const state = await vegaGet();
    expect(state.shortcut).toBe("⌃⌥Space");
    expect(state.settings).toEqual(defaultVegaSettings());
    await expect(
      vegaSet({ services: [] } as unknown as VegaSettingsPatch),
    ).rejects.toThrow("Vega can't do that.");
    await expect(vegaAsk("open steam", "pc")).rejects.toThrow(
      "Add a service and its key in Antcloud, Settings, Vega.",
    );
  });
});
