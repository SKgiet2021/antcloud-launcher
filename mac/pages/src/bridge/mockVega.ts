import type {
  VegaFormat,
  VegaJob,
  VegaLiveKind,
  VegaModel,
  VegaModelKind,
  VegaModelPick,
  VegaModelsResult,
  VegaSense,
  VegaService,
  VegaSettings,
  VegaState,
  VegaTestResult,
} from "./types";
import {
  VEGA_ADDRESS_ERROR,
  cleanVegaText,
  defaultVegaSettings,
  isLocalVegaAddress,
  normalizedAddress,
  validVegaAddress,
  vegaAddressHost,
  vegaKeyProblem,
} from "@/lib/nova/vegaModel";

/* ————————————————————————————————————————————————————————————————————————————
   MockVegaHost — believable answers for the Vega settings calls, used by the
   MockHostBridge and by the browser preview when no `window.nova` is there.
   It follows the same rules as VegaDesk.swift and never puts a key in a reply.
   ———————————————————————————————————————————————————————————————————————————— */

const SEARCH_ADDRESS = "https://api.search.tinyfish.ai";
const DELAY_MS = 10;
const REFUSED_KEY = "The service refused the key. Check that it is complete and try again.";

interface ModelSpec {
  id: string;
  kind: VegaModelKind;
  takes: VegaSense[];
  gives: VegaSense[];
  known?: boolean;
  context?: number;
}

const T: VegaSense = "text";
const I: VegaSense = "image";
const A: VegaSense = "audio";
const V: VegaSense = "video";
const F: VegaSense = "file";

const OPENAI_MODELS: readonly ModelSpec[] = [
  { id: "gpt-6.2-sol", kind: "chat", takes: [T, I, F], gives: [T], context: 1_048_576 },
  { id: "gpt-6.3-astra", kind: "chat", takes: [T, I, A, F], gives: [T], context: 1_048_576 },
  { id: "gpt-6-luna", kind: "chat", takes: [T, I], gives: [T], context: 256_000 },
  { id: "gpt-6-mini", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
  { id: "gpt-6-nano", kind: "chat", takes: [T], gives: [T], context: 64_000 },
  { id: "gpt-5.2", kind: "chat", takes: [T, I, F], gives: [T], context: 400_000 },
  { id: "gpt-5.2-mini", kind: "chat", takes: [T, I], gives: [T], context: 200_000 },
  { id: "gpt-5.1", kind: "chat", takes: [T, I], gives: [T], context: 256_000 },
  { id: "gpt-5", kind: "chat", takes: [T, I], gives: [T], context: 200_000 },
  { id: "gpt-5-mini", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
  { id: "gpt-5-nano", kind: "chat", takes: [T, I], gives: [T], context: 64_000 },
  { id: "gpt-4.1", kind: "chat", takes: [T, I, F], gives: [T], context: 1_048_576 },
  { id: "gpt-4.1-mini", kind: "chat", takes: [T, I], gives: [T], context: 1_048_576 },
  { id: "gpt-4.1-nano", kind: "chat", takes: [T], gives: [T], context: 1_048_576 },
  { id: "gpt-4o", kind: "chat", takes: [T, I, A], gives: [T], context: 128_000 },
  { id: "gpt-4o-mini", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
  { id: "gpt-4o-audio-preview", kind: "chat", takes: [T, A], gives: [T, A], context: 128_000 },
  { id: "gpt-3.5-turbo", kind: "chat", takes: [T], gives: [T], context: 16_000 },
  { id: "gpt-5-preview-x", kind: "chat", takes: [T], gives: [T], known: false },
  { id: "o4-mini", kind: "chat", takes: [T, I], gives: [T], context: 200_000 },
  { id: "o3", kind: "chat", takes: [T, I], gives: [T], context: 200_000 },
  { id: "o3-mini", kind: "chat", takes: [T], gives: [T], context: 200_000 },
  { id: "gpt-oss-120b", kind: "chat", takes: [T], gives: [T], context: 128_000 },
  { id: "gpt-transcribe", kind: "hears", takes: [A], gives: [T] },
  { id: "gpt-4o-transcribe", kind: "hears", takes: [A], gives: [T] },
  { id: "gpt-4o-mini-transcribe", kind: "hears", takes: [A], gives: [T] },
  { id: "whisper-1", kind: "hears", takes: [A], gives: [T] },
  { id: "whisper-large-v3", kind: "hears", takes: [A], gives: [T] },
  { id: "gpt-live-transcribe", kind: "hears", takes: [A], gives: [T] },
  { id: "gpt-realtime-2.1", kind: "live", takes: [T, A], gives: [T, A], context: 32_000 },
  { id: "gpt-realtime-2.1-mini", kind: "live", takes: [T, A], gives: [T, A], context: 32_000 },
  { id: "gpt-realtime-1.5", kind: "live", takes: [T, A], gives: [T, A], context: 32_000 },
  { id: "tts-1", kind: "speaks", takes: [T], gives: [A] },
  { id: "tts-1-hd", kind: "speaks", takes: [T], gives: [A] },
  { id: "gpt-4o-mini-tts", kind: "speaks", takes: [T], gives: [A] },
  { id: "text-embedding-3-large", kind: "other", takes: [T], gives: [], context: 8_192 },
  { id: "text-embedding-3-small", kind: "other", takes: [T], gives: [], context: 8_192 },
  { id: "omni-moderation-latest", kind: "other", takes: [T], gives: [] },
  { id: "dall-e-3", kind: "other", takes: [T], gives: [I] },
  { id: "gpt-image-1", kind: "other", takes: [T], gives: [I] },
];

const ANTHROPIC_MODELS: readonly ModelSpec[] = [
  { id: "claude-sonnet-5-6", kind: "chat", takes: [T, I, F], gives: [T], context: 200_000 },
  { id: "claude-haiku-5-5", kind: "chat", takes: [T, I, F], gives: [T], context: 200_000 },
  { id: "claude-opus-5-6", kind: "chat", takes: [T, I, F], gives: [T], context: 200_000 },
  { id: "claude-3-5-sonnet", kind: "chat", takes: [T, I, F], gives: [T], context: 200_000 },
  { id: "claude-3-haiku", kind: "chat", takes: [T, I], gives: [T], context: 200_000 },
];

const GEMINI_MODELS: readonly ModelSpec[] = [
  { id: "gemini-3.8-flash", kind: "chat", takes: [T, I, A, V, F], gives: [T], context: 1_048_576 },
  { id: "gemini-3.5-flash-lite", kind: "chat", takes: [T, I, A, V], gives: [T], context: 1_048_576 },
  { id: "gemini-2.5-flash", kind: "chat", takes: [T, I, A, V, F], gives: [T], context: 1_048_576 },
  { id: "gemini-2.5-pro", kind: "chat", takes: [T, I, A, V, F], gives: [T], context: 2_097_152 },
  { id: "gemini-4-live", kind: "live", takes: [T, A, V, I], gives: [T, A], context: 1_048_576 },
  { id: "gemini-4-live-translate", kind: "other", takes: [A], gives: [A], context: 32_000 },
  { id: "gemini-3.5-transcribe-live", kind: "hears", takes: [A], gives: [T] },
  { id: "gemini-embedding-001", kind: "other", takes: [T], gives: [], context: 8_192 },
];

const OPENROUTER_MODELS: readonly ModelSpec[] = [
  { id: "openai/gpt-4o", kind: "chat", takes: [T, I, A], gives: [T], context: 128_000 },
  { id: "openai/gpt-4o-mini", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
  { id: "anthropic/claude-sonnet-4", kind: "chat", takes: [T, I, F], gives: [T], context: 200_000 },
  { id: "google/gemini-2.5-pro", kind: "chat", takes: [T, I, A, V, F], gives: [T], context: 1_000_000 },
  { id: "meta-llama/llama-4-maverick", kind: "chat", takes: [T, I], gives: [T], context: 1_000_000 },
  { id: "deepseek/deepseek-r1", kind: "chat", takes: [T], gives: [T], context: 128_000 },
  { id: "openai/gpt-4o-mini-transcribe", kind: "hears", takes: [A], gives: [T], context: 128_000 },
  { id: "openai/tts-1", kind: "speaks", takes: [T], gives: [A] },
  { id: "openai/gpt-realtime-2.1", kind: "live", takes: [T, A], gives: [T, A], context: 32_000 },
  { id: "black-forest-labs/flux-schnell", kind: "other", takes: [T], gives: [I] },
];

const COMMANDCODE_MODELS: readonly ModelSpec[] = [
  { id: "deepseek/deepseek-v4.1-flash", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
  { id: "commandcode-fast", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
  { id: "commandcode-pro", kind: "chat", takes: [T, I, F], gives: [T], context: 256_000 },
  { id: "commandcode-embed", kind: "other", takes: [T], gives: [], context: 8_192 },
];

const LOCAL_MODELS: readonly ModelSpec[] = [
  { id: "qwen3-vl:8b", kind: "chat", takes: [T, I], gives: [T], context: 32_768 },
  { id: "qwen3-vl:32b", kind: "chat", takes: [T, I], gives: [T], context: 131_072 },
  { id: "qwen3:8b", kind: "chat", takes: [T], gives: [T], context: 40_960 },
  { id: "gemma3", kind: "chat", takes: [T, I], gives: [T], context: 8_192 },
  { id: "llava", kind: "chat", takes: [T, I], gives: [T], context: 4_096 },
  { id: "llama3.2-vision", kind: "chat", takes: [T, I], gives: [T], context: 131_072 },
  { id: "nomic-embed-text", kind: "other", takes: [T], gives: [], context: 8_192 },
];

/** 120 models for "Other", with every kind of model in the list. */
const OTHER_MODELS: readonly ModelSpec[] = (() => {
  const families = [
    "nova",
    "atlas",
    "orbit",
    "pine",
    "river",
    "cedar",
    "quartz",
    "delta",
    "echo",
    "flux",
    "grove",
    "harbor",
    "iris",
    "juno",
    "kite",
    "lumen",
    "moss",
    "nimbus",
    "opal",
    "prism",
  ];
  const kinds: ReadonlyArray<{
    slug: string;
    kind: VegaModelKind;
    takes: VegaSense[];
    gives: VegaSense[];
    context?: number;
    known?: boolean;
  }> = [
    { slug: "vision", kind: "chat", takes: [T, I], gives: [T], context: 128_000 },
    { slug: "mini", kind: "chat", takes: [T], gives: [T], context: 32_000 },
    { slug: "omni", kind: "chat", takes: [T, I, A, V, F], gives: [T], context: 256_000 },
    { slug: "hears", kind: "hears", takes: [A], gives: [T] },
    { slug: "speaks", kind: "speaks", takes: [T], gives: [A] },
    { slug: "embed", kind: "other", takes: [T], gives: [], context: 8_192 },
    { slug: "live", kind: "live", takes: [T, A], gives: [T, A], context: 32_000 },
    { slug: "unknown", kind: "chat", takes: [T], gives: [T], known: false },
  ];
  const out: ModelSpec[] = [];
  for (let index = 0; index < 120; index++) {
    const family = families[index % families.length];
    const variant = kinds[index % kinds.length];
    const group = Math.floor(index / families.length) + 1;
    out.push({
      id: `${family}-${variant.slug}-${group}`,
      kind: variant.kind,
      takes: variant.takes,
      gives: variant.gives,
      ...(variant.context != null ? { context: variant.context } : {}),
      ...(variant.known === false ? { known: false } : {}),
    });
  }
  return out;
})();

function plainName(name: string): string {
  const lower = name.toLowerCase();
  const tail = lower.includes("/") ? lower.slice(lower.lastIndexOf("/") + 1) : lower;
  return tail.replace(/:[a-z0-9.-]+$/, "");
}

function liveKindFor(address: string): VegaLiveKind | undefined {
  const host = vegaAddressHost(address);
  if (host === "generativelanguage.googleapis.com") return "gemini";
  if (host === "api.openai.com") return "openai";
  return undefined;
}

function makeModel(spec: ModelSpec, service: VegaService): VegaModel {
  const takes = [...spec.takes];
  const gives = [...spec.gives];
  const known = spec.known !== false;
  const plain = plainName(spec.id);
  const lower = spec.id.toLowerCase();
  const serviceHost = vegaAddressHost(service.address);
  const liveKind = liveKindFor(service.address);
  const fits: VegaJob[] = [];
  if ((spec.kind === "chat" && takes.includes("image") && gives.includes("text")) || (spec.kind === "chat" && !known)) {
    fits.push("brain");
  }
  if (spec.kind === "hears" && service.format === "openai" && !/live|realtime/.test(lower)) fits.push("hearing");
  if (spec.kind === "speaks" && service.format === "openai") fits.push("speaking");
  if (spec.kind === "live" && liveKind) {
    if (liveKind === "openai") {
      if (plain.startsWith("gpt-realtime")) fits.push("live");
    } else if (!lower.includes("duplex")) {
      fits.push("live");
    }
  }
  const suggested: VegaJob[] = [];
  if (fits.includes("brain")) {
    if (serviceHost === "api.openai.com" && plain === "gpt-6.2-sol") suggested.push("brain");
    else if (serviceHost === "api.anthropic.com" && plain === "claude-sonnet-5-6") suggested.push("brain");
    else if (serviceHost === "generativelanguage.googleapis.com" && plain === "gemini-3.8-flash") {
      suggested.push("brain");
    } else if (serviceHost === "api.commandcode.ai" && plain === "deepseek-v4.1-flash") suggested.push("brain");
    else if (isLocalVegaAddress(service.address) && plain.startsWith("qwen3-vl")) suggested.push("brain");
  }
  if (fits.includes("hearing") && plain === "gpt-transcribe") suggested.push("hearing");
  if (fits.includes("live") && (plain === "gpt-realtime-2.1" || plain === "gemini-4-live")) suggested.push("live");
  return {
    id: spec.id,
    name: spec.id,
    kind: spec.kind,
    takes,
    gives,
    known,
    ...(spec.context != null ? { context: spec.context } : {}),
    fits,
    suggested,
  };
}

function modelRank(model: VegaModel): number {
  if (model.suggested.length > 0) return 0;
  if (model.fits.length > 0) return 1;
  return model.known ? 2 : 3;
}

function compareModels(a: VegaModel, b: VegaModel): number {
  const rank = modelRank(a) - modelRank(b);
  if (rank !== 0) return rank;
  return a.name.localeCompare(b.name, undefined, { sensitivity: "base", numeric: true });
}

function randomServiceId(existing: readonly VegaService[]): string {
  for (let attempt = 0; attempt < 20; attempt++) {
    let id = "";
    if (typeof crypto !== "undefined" && typeof crypto.getRandomValues === "function") {
      const bytes = new Uint8Array(4);
      crypto.getRandomValues(bytes);
      id = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
    } else {
      id = Math.floor(Math.random() * 0xffffffff)
        .toString(16)
        .padStart(8, "0");
    }
    if (!existing.some((service) => service.id === id)) return id;
  }
  return `s${Date.now().toString(16).slice(-7)}`;
}

export class MockVegaHost {
  private settings: VegaSettings = defaultVegaSettings();
  /** What was saved for each service id (or "search") and the host it belongs to. Never sent back. */
  private savedKeys = new Map<string, { host: string; key: string }>();

  async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    await new Promise((resolve) => setTimeout(resolve, DELAY_MS));
    return this.call(method, payload) as T;
  }

  private call(method: string, payload?: unknown): unknown {
    switch (method) {
      case "vega.get":
        return this.state();
      case "vega.ask":
        return this.ask(payload);
      case "vega.set":
        return this.set(payload);
      case "vega.addService":
        return this.addService(payload);
      case "vega.removeService":
        return this.removeService(payload);
      case "vega.setKey":
        return this.setKey(payload);
      case "vega.removeKey":
        return this.removeKey(payload);
      case "vega.test":
        return this.test(payload);
      case "vega.models":
        return { models: this.models(payload) } satisfies VegaModelsResult;
      case "vega.show":
      case "vega.forget":
        return this.state();
      default:
        throw new Error("Vega can't do that.");
    }
  }

  private serviceNeedsKey(service: VegaService): boolean {
    return !isLocalVegaAddress(service.address);
  }

  private hasKey(id: string, address: string): boolean {
    const host = vegaAddressHost(address);
    if (!host) return false;
    return this.savedKeys.get(id)?.host === host;
  }

  private keyFor(id: string, address: string): string {
    return this.hasKey(id, address) ? (this.savedKeys.get(id)?.key ?? "") : "";
  }

  private state(): VegaState {
    const keys: Record<string, boolean> = {};
    const needsKey: Record<string, boolean> = {};
    const live: Record<string, VegaLiveKind> = {};
    for (const service of this.settings.services) {
      needsKey[service.id] = this.serviceNeedsKey(service);
      keys[service.id] = this.hasKey(service.id, service.address);
      const kind = liveKindFor(service.address);
      if (kind) live[service.id] = kind;
    }
    needsKey.search = true;
    keys.search = this.hasKey("search", SEARCH_ADDRESS);
    const brainService = this.settings.services.find((service) => service.id === this.settings.brain.service);
    const ready = Boolean(
      this.settings.enabled &&
        brainService &&
        this.settings.brain.model.trim() !== "" &&
        (keys[brainService.id] || !needsKey[brainService.id]),
    );
    return {
      settings: structuredClone(this.settings),
      keys,
      needsKey,
      live,
      shortcut: "⌃⌥Space",
      ready,
    };
  }

  private ask(payload: unknown): VegaState {
    const raw = (payload ?? {}) as { text?: unknown; as?: unknown };
    const text = typeof raw.text === "string" ? cleanVegaText(raw.text) : "";
    if (!text || (raw.as !== "pc" && raw.as !== "ask")) {
      throw new Error("Vega could not read that request.");
    }
    if (!this.state().ready) throw new Error("Add a service and its key in Antcloud, Settings, Vega.");
    return this.state();
  }

  private cleanPick(value: unknown): VegaModelPick {
    if (!value || typeof value !== "object") throw new Error("Vega could not read that request.");
    const raw = value as { service?: unknown; model?: unknown };
    const service = typeof raw.service === "string" ? raw.service.trim() : "";
    const model = cleanVegaText(typeof raw.model === "string" ? raw.model : "");
    if (service !== "" && !this.settings.services.some((item) => item.id === service)) {
      throw new Error("That service isn't there any more.");
    }
    return { service, model };
  }

  private set(payload: unknown): VegaState {
    const incoming = (payload as { settings?: unknown } | null)?.settings;
    if (!incoming || typeof incoming !== "object") throw new Error("Vega could not read that request.");
    const patch = incoming as Record<string, unknown>;
    if (Object.prototype.hasOwnProperty.call(patch, "services")) throw new Error("Vega can't do that.");
    const next: VegaSettings = structuredClone(this.settings);
    if ("enabled" in patch) next.enabled = Boolean(patch.enabled);
    if ("search" in patch) next.search = Boolean(patch.search);
    if ("everyStep" in patch) next.everyStep = Boolean(patch.everyStep);
    if ("watchesLive" in patch) next.watchesLive = Boolean(patch.watchesLive);
    if ("remembers" in patch) next.remembers = Boolean(patch.remembers);
    if ("agent" in patch) {
      if (patch.agent !== "live" && patch.agent !== "both") {
        throw new Error("Vega could not read that request.");
      }
      next.agent = patch.agent;
    }
    if ("confirm" in patch) {
      if (patch.confirm !== "click" && patch.confirm !== "voice") {
        throw new Error("Vega could not read that request.");
      }
      next.confirm = patch.confirm;
    }
    if ("brain" in patch) next.brain = this.cleanPick(patch.brain);
    if ("hearing" in patch) {
      const raw = patch.hearing as { how?: unknown; pick?: unknown } | null;
      if (!raw || typeof raw !== "object") throw new Error("Vega could not read that request.");
      if (raw.how !== "mac" && raw.how !== "service") throw new Error("Vega could not read that request.");
      next.hearing = { how: raw.how, pick: this.cleanPick(raw.pick) };
    }
    if ("speaking" in patch) {
      const raw = patch.speaking as { how?: unknown; pick?: unknown; speaker?: unknown } | null;
      if (!raw || typeof raw !== "object") throw new Error("Vega could not read that request.");
      if (raw.how !== "off" && raw.how !== "mac" && raw.how !== "service") {
        throw new Error("Vega could not read that request.");
      }
      next.speaking = {
        how: raw.how,
        pick: this.cleanPick(raw.pick),
        speaker: cleanVegaText(typeof raw.speaker === "string" ? raw.speaker : ""),
      };
    }
    if ("live" in patch) {
      const raw = patch.live as { on?: unknown; pick?: unknown; speaker?: unknown } | null;
      if (!raw || typeof raw !== "object") throw new Error("Vega could not read that request.");
      next.live = {
        on: Boolean(raw.on),
        pick: this.cleanPick(raw.pick),
        speaker: cleanVegaText(typeof raw.speaker === "string" ? raw.speaker : ""),
      };
    }
    this.settings = next;
    return this.state();
  }

  private addService(payload: unknown): VegaState & { added: string } {
    const raw = (payload ?? {}) as { name?: unknown; format?: unknown; address?: unknown; key?: unknown };
    const addressText = typeof raw.address === "string" ? raw.address.trim() : "";
    if (!addressText) throw new Error("Add an address for this service.");
    if (!validVegaAddress(addressText)) throw new Error(VEGA_ADDRESS_ERROR);
    const address = normalizedAddress(addressText);
    const format: VegaFormat | null = raw.format === "anthropic" ? "anthropic" : raw.format === "openai" ? "openai" : null;
    if (!format) throw new Error("Vega could not read that request.");
    if (this.settings.services.length >= 20) throw new Error("You can add at most 20 services.");
    if (
      this.settings.services.some(
        (service) => service.format === format && normalizedAddress(service.address) === address,
      )
    ) {
      throw new Error("You already added this service.");
    }
    const host = vegaAddressHost(address);
    const name = cleanVegaText(typeof raw.name === "string" ? raw.name : "") || host;
    if (name.length > 40) throw new Error("The name can be at most 40 characters.");
    const key = typeof raw.key === "string" ? raw.key.trim() : "";
    const local = isLocalVegaAddress(address);
    if (!local && key === "") throw new Error("Add a key for this service.");
    if (key !== "") {
      const problem = vegaKeyProblem(key);
      if (problem) throw new Error(problem);
    }
    const id = randomServiceId(this.settings.services);
    if (key !== "") this.savedKeys.set(id, { host, key });
    this.settings.services = [...this.settings.services, { id, name, format, address }];
    return { ...this.state(), added: id };
  }

  private removeService(payload: unknown): VegaState {
    const id = (payload as { service?: unknown } | null)?.service;
    if (typeof id !== "string" || !this.settings.services.some((service) => service.id === id)) {
      throw new Error("That service isn't there any more.");
    }
    this.settings.services = this.settings.services.filter((service) => service.id !== id);
    this.savedKeys.delete(id);
    const clear = (pick: VegaModelPick): VegaModelPick =>
      pick.service === id ? { service: "", model: "" } : pick;
    this.settings.brain = clear(this.settings.brain);
    this.settings.hearing = { ...this.settings.hearing, pick: clear(this.settings.hearing.pick) };
    this.settings.speaking = { ...this.settings.speaking, pick: clear(this.settings.speaking.pick) };
    this.settings.live = { ...this.settings.live, pick: clear(this.settings.live.pick) };
    return this.state();
  }

  private setKey(payload: unknown): VegaState {
    const { service, key } = (payload ?? {}) as { service?: unknown; key?: unknown };
    if (typeof service !== "string" || typeof key !== "string") throw new Error("Vega could not read that request.");
    let address: string;
    if (service === "search") {
      address = SEARCH_ADDRESS;
    } else {
      const found = this.settings.services.find((item) => item.id === service);
      if (!found) throw new Error("That service isn't there any more.");
      address = found.address;
    }
    const problem = vegaKeyProblem(key);
    if (problem) throw new Error(problem);
    const host = vegaAddressHost(address);
    if (!host) throw new Error("Add an address for this service first.");
    this.savedKeys.set(service, { host, key });
    return this.state();
  }

  private removeKey(payload: unknown): VegaState {
    const service = (payload as { service?: unknown } | null)?.service;
    if (typeof service !== "string") throw new Error("Vega could not read that request.");
    if (service !== "search" && !this.settings.services.some((item) => item.id === service)) {
      throw new Error("That service isn't there any more.");
    }
    this.savedKeys.delete(service);
    return this.state();
  }

  private models(payload: unknown): VegaModel[] {
    const serviceId = (payload as { service?: unknown } | null)?.service;
    if (typeof serviceId !== "string") throw new Error("Vega could not read that request.");
    const service = this.settings.services.find((item) => item.id === serviceId);
    if (!service) throw new Error("That service isn't there any more.");
    const needs = this.serviceNeedsKey(service);
    const key = needs ? this.keyFor(service.id, service.address) : "";
    if (needs && !key) throw new Error("Add a key for this service first.");
    if (key.toLowerCase().includes("wrong")) throw new Error(REFUSED_KEY);
    return this.listModels(service);
  }

  private listModels(service: VegaService): VegaModel[] {
    const host = vegaAddressHost(service.address);
    let specs: readonly ModelSpec[];
    if (isLocalVegaAddress(service.address)) specs = LOCAL_MODELS;
    else if (host === "api.openai.com") specs = OPENAI_MODELS;
    else if (host === "api.anthropic.com") specs = ANTHROPIC_MODELS;
    else if (host === "generativelanguage.googleapis.com") specs = GEMINI_MODELS;
    else if (host === "openrouter.ai") specs = OPENROUTER_MODELS;
    else if (host === "api.commandcode.ai") specs = COMMANDCODE_MODELS;
    else specs = OTHER_MODELS;
    return specs.map((spec) => makeModel(spec, service)).sort(compareModels);
  }

  private test(payload: unknown): VegaTestResult {
    const job = (payload as { job?: unknown } | null)?.job;
    const jobs = ["brain", "hearing", "speaking", "live", "search"];
    if (typeof job !== "string" || !jobs.includes(job)) throw new Error("Vega could not read that request.");
    if (job === "search") {
      if (!this.hasKey("search", SEARCH_ADDRESS)) return { ok: false, message: "Add a key for web search first." };
      const key = this.keyFor("search", SEARCH_ADDRESS);
      if (key.toLowerCase().includes("wrong")) return { ok: false, message: REFUSED_KEY };
      return { ok: true, message: "It works. Web search answered." };
    }
    if (job === "hearing" && this.settings.hearing.how !== "service") {
      return { ok: true, message: "This Mac listens. It works." };
    }
    if (job === "speaking" && this.settings.speaking.how !== "service") {
      return this.settings.speaking.how === "mac"
        ? { ok: true, message: "This Mac's voice works." }
        : { ok: false, message: "Turn on answers aloud first." };
    }
    if (job === "live" && !this.settings.live.on) {
      return { ok: false, message: "Turn on live conversation first." };
    }
    const pick =
      job === "brain"
        ? this.settings.brain
        : job === "hearing"
          ? this.settings.hearing.pick
          : job === "speaking"
            ? this.settings.speaking.pick
            : this.settings.live.pick;
    if (!pick.service || !pick.model) {
      return { ok: false, message: job === "brain" ? "Pick a main model first." : "Pick a model first." };
    }
    const service = this.settings.services.find((item) => item.id === pick.service);
    if (!service) return { ok: false, message: "That service isn't there any more." };
    if (job === "live" && !liveKindFor(service.address)) {
      return { ok: false, message: "This service has no live conversation." };
    }
    const needs = this.serviceNeedsKey(service);
    const key = needs ? this.keyFor(service.id, service.address) : "";
    if (needs && !key) return { ok: false, message: "Add a key for this service first." };
    if (key.toLowerCase().includes("wrong")) return { ok: false, message: REFUSED_KEY };
    switch (job) {
      case "brain":
        return { ok: true, message: "It works. The model answered." };
      case "hearing":
        return { ok: true, message: "It works. The listening model answered." };
      case "speaking":
        return { ok: true, message: "It works. The voice answered." };
      case "live":
        return { ok: true, message: "It works. The live service answered." };
      default:
        return { ok: false, message: "Vega could not read that request." };
    }
  }
}
