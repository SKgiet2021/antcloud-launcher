import type {
  VegaAgent,
  VegaConfirm,
  VegaFormat,
  VegaModel,
  VegaSense,
  VegaSettings,
  VegaState,
} from "@/bridge/types";

/* ————————————————————————————————————————————————————————————————————————————
   Pure Vega rules shared by the page, the mock host and the tests. The Swift
   side (VegaSettings.swift, VegaDesk.swift) is the source of truth; these
   copies keep the browser preview and the mock bridge behaving the same.
   ———————————————————————————————————————————————————————————————————————————— */

export const VEGA_LOCAL_ADDRESS = "http://localhost:11434/v1";
export const VEGA_TEXT_LIMIT = 300;

export type VegaPresetId =
  | "openai"
  | "anthropic"
  | "gemini"
  | "openrouter"
  | "commandcode"
  | "local";

export interface VegaPreset {
  id: VegaPresetId;
  name: string;
  format: VegaFormat;
  address: string;
}

/** The presets the add form offers. "Other" is added by the page. */
export const VEGA_PRESETS: readonly VegaPreset[] = [
  { id: "openai", name: "OpenAI", format: "openai", address: "https://api.openai.com/v1" },
  { id: "anthropic", name: "Anthropic", format: "anthropic", address: "https://api.anthropic.com/v1" },
  {
    id: "gemini",
    name: "Google Gemini",
    format: "openai",
    address: "https://generativelanguage.googleapis.com/v1beta/openai",
  },
  { id: "openrouter", name: "OpenRouter", format: "openai", address: "https://openrouter.ai/api/v1" },
  { id: "commandcode", name: "CommandCode", format: "openai", address: "https://api.commandcode.ai/provider/v1" },
  { id: "local", name: "On this Mac (Ollama)", format: "openai", address: VEGA_LOCAL_ADDRESS },
];

export const VEGA_PRESET_BY_ID: Readonly<Record<VegaPresetId, VegaPreset>> = Object.fromEntries(
  VEGA_PRESETS.map((preset) => [preset.id, preset]),
) as Record<VegaPresetId, VegaPreset>;

export function defaultVegaSettings(): VegaSettings {
  return {
    enabled: false,
    services: [],
    brain: { service: "", model: "" },
    hearing: { how: "mac", pick: { service: "", model: "" } },
    speaking: { how: "off", pick: { service: "", model: "" }, speaker: "alloy" },
    live: { on: false, pick: { service: "", model: "" }, speaker: "" },
    search: false,
    everyStep: false,
    remembers: true,
    watchesLive: true,
    agent: "live",
    confirm: "click",
  };
}

/** Who does the work. An older app sends no agent: that counts as "live". */
export function vegaAgentChoice(settings: { agent?: unknown } | null | undefined): VegaAgent {
  return settings?.agent === "both" ? "both" : "live";
}

/** How Vega asks before risky steps. An older app sends no confirm, or an unknown value: that counts as "click". */
export function vegaConfirmChoice(settings: { confirm?: unknown } | null | undefined): VegaConfirm {
  return settings?.confirm === "voice" ? "voice" : "click";
}

export function cleanVegaText(text: string): string {
  const trimmed = text.trim();
  return trimmed.slice(0, VEGA_TEXT_LIMIT).trim();
}

export function normalizedAddress(address: string): string {
  return address.trim().replace(/\/+$/, "");
}

/** The host and port a key belongs to. Mirrors ServiceAddress.host in Swift. */
export function vegaAddressHost(address: string): string {
  const clean = normalizedAddress(address);
  if (!clean) return "";
  try {
    const url = new URL(clean);
    const host = url.hostname.toLowerCase();
    return url.port ? `${host}:${url.port}` : host;
  } catch {
    return "";
  }
}

export function isLocalVegaAddress(address: string): boolean {
  const clean = normalizedAddress(address);
  if (!clean) return false;
  try {
    const url = new URL(clean);
    return (
      url.protocol === "http:" &&
      ["localhost", "127.0.0.1", "[::1]", "::1"].includes(url.hostname.toLowerCase())
    );
  } catch {
    return false;
  }
}

/** An empty address is allowed; anything else must be https, or http to this Mac. */
export function validVegaAddress(address: string): boolean {
  const clean = normalizedAddress(address);
  if (!clean) return true;
  try {
    const url = new URL(clean);
    if (url.username || url.password || url.search || url.hash) return false;
    if (url.protocol === "https:") return Boolean(url.hostname);
    if (url.protocol === "http:") {
      return ["localhost", "127.0.0.1", "[::1]", "::1"].includes(url.hostname.toLowerCase());
    }
    return false;
  } catch {
    return false;
  }
}

export const VEGA_ADDRESS_ERROR = "The address must begin with https://";
export const VEGA_KEY_ERROR =
  "A key must be 8 to 512 characters long, with only letters, numbers and symbols, and no spaces.";

/** A clear sentence when this is not a key we can keep, or null when it is fine. */
export function vegaKeyProblem(key: string): string | null {
  if (key.length < 8 || key.length > 512) return VEGA_KEY_ERROR;
  for (let index = 0; index < key.length; index++) {
    const code = key.charCodeAt(index);
    if (code < 0x21 || code > 0x7e) return VEGA_KEY_ERROR;
  }
  return null;
}

/** The one thing missing next on the way to a ready Vega, or null when ready. */
export function vegaNextStep(state: VegaState): string | null {
  if (state.ready) return null;
  const { settings, keys, needsKey } = state;
  if (settings.services.length === 0) return "Add a service first.";
  const service = settings.services.find((item) => item.id === settings.brain.service);
  if (!service || !settings.brain.model.trim()) return "Pick a main model.";
  if (needsKey[service.id] && !keys[service.id]) return `Add the key for ${service.name}.`;
  if (!settings.enabled) return "Turn on Use Vega.";
  return null;
}

/** Context in a short form: 1000000 -> "1M", 256000 -> "256K". */
export function formatVegaContext(tokens: number): string {
  if (!Number.isFinite(tokens) || tokens <= 0) return "";
  if (tokens >= 1_000_000) {
    const millions = Math.round((tokens / 1_000_000) * 10) / 10;
    return `${Number.isInteger(millions) ? millions : millions.toFixed(1)}M`;
  }
  if (tokens >= 1000) return `${Math.round(tokens / 1000)}K`;
  return String(tokens);
}

const MULTI_SENSES: readonly VegaSense[] = ["image", "audio", "video"];

/** A chat model that takes at least two of pictures, sound and video. */
export function vegaModelIsMultiPurpose(model: VegaModel): boolean {
  if (model.kind !== "chat") return false;
  return MULTI_SENSES.filter((sense) => model.takes.includes(sense)).length >= 2;
}

/** The one word in front of a model's symbols. */
export function vegaModelBadge(model: VegaModel): string {
  if (!model.known) return "Not sure";
  switch (model.kind) {
    case "live":
      return "Live";
    case "hears":
      return "Listens";
    case "speaks":
      return "Speaks";
    case "other":
      return "Not usable";
    case "chat":
      if (vegaModelIsMultiPurpose(model)) return "Multi-purpose";
      if (model.takes.includes("image")) return "Sees pictures";
      return "Text";
  }
}

/** Why a model's badge says "Not sure", or undefined when the service told us. */
export function vegaModelBadgeTitle(model: VegaModel): string | undefined {
  return model.known ? undefined : "This service doesn't say what the model can do. Try it with Test.";
}

/** What a model needs to have for a job to be a good fit, for the picker's warning. */
export function vegaModelMissingForJob(model: VegaModel, job: "brain" | "hearing" | "speaking" | "live"): string | null {
  if (job === "brain" && !model.takes.includes("image")) {
    return "This model can't see pictures, so it can't see your PC.";
  }
  return "This model isn't made for this job.";
}

/* ——— model names in the picker: newest version first ——— */

interface NameNumber {
  start: number;
  end: number;
  parts: number[];
  letters: string;
  date: boolean;
  size: boolean;
}

/** Where dates like 20250514 or 2024-08-06 sit in a model name. */
function dateSpans(lower: string): Array<[number, number]> {
  const spans: Array<[number, number]> = [];
  const compact = /(?:19|20)\d{6}/g;
  const dashed = /(?:19|20)\d{2}[-_]\d{1,2}(?:[-_]\d{1,2})?/g;
  for (const pattern of [compact, dashed]) {
    let match: RegExpExecArray | null;
    while ((match = pattern.exec(lower)) !== null) {
      const before = match.index === 0 ? "" : lower[match.index - 1];
      const after = lower[match.index + match[0].length] ?? "";
      if (/\d/.test(before) || /\d/.test(after)) continue;
      spans.push([match.index, match.index + match[0].length]);
    }
  }
  return spans;
}

function nameNumbers(lower: string, spans: Array<[number, number]>): NameNumber[] {
  const out: NameNumber[] = [];
  const pattern = /(\d+(?:\.\d+)*)([a-z]*)/g;
  let match: RegExpExecArray | null;
  while ((match = pattern.exec(lower)) !== null) {
    const start = match.index;
    const letters = match[2] ?? "";
    out.push({
      start,
      end: start + match[0].length,
      parts: match[1].split(".").map(Number),
      letters,
      date: spans.some(([from, to]) => start >= from && start < to),
      // "8b", "32b": the number of parameters, not a version.
      size: /^b$/i.test(letters),
    });
  }
  return out;
}

interface NameOrder {
  version: number[] | null;
  dated: number | null;
}

function nameOrder(name: string): NameOrder {
  const lower = name.toLowerCase();
  const spans = dateSpans(lower);
  const dated = spans.length
    ? Math.max(...spans.map(([from, to]) => Number(lower.slice(from, to).replace(/\D/g, "")) || 0))
    : null;
  const numbers = nameNumbers(lower, spans);
  const first = numbers.findIndex((item) => !item.date && !item.size);
  if (first === -1) return { version: null, dated };
  const version = [...numbers[first].parts];
  // "claude-3-5-sonnet" and "claude-sonnet-5-6": joined numbers are one version.
  if (numbers[first].letters === "") {
    let previous = numbers[first];
    for (let index = first + 1; index < numbers.length; index += 1) {
      const next = numbers[index];
      if (!/^[-_]$/.test(lower.slice(previous.end, next.start))) break;
      if (next.date || next.size || next.letters !== "") break;
      version.push(...next.parts);
      previous = next;
    }
  }
  return { version, dated };
}

function naturalCompare(a: string, b: string): number {
  const left = a.toLowerCase().match(/\d+|\D+/g) ?? [];
  const right = b.toLowerCase().match(/\d+|\D+/g) ?? [];
  const length = Math.max(left.length, right.length);
  for (let index = 0; index < length; index += 1) {
    const x = left[index];
    const y = right[index];
    if (x === undefined) return -1;
    if (y === undefined) return 1;
    const xNumber = /^\d/.test(x);
    const yNumber = /^\d/.test(y);
    if (xNumber && yNumber) {
      const difference = Number(x) - Number(y);
      if (difference !== 0) return difference;
      if (x.length !== y.length) return x.length - y.length;
    } else if (x !== y) {
      return x < y ? -1 : 1;
    }
  }
  return 0;
}

/**
 * Newest version first by the version number in the name; names of the same
 * version stay in natural order, with dated snapshots after the plain name.
 */
export function compareModelNames(a: string, b: string): number {
  const left = nameOrder(a);
  const right = nameOrder(b);
  if (left.version || right.version) {
    if (!left.version) return 1;
    if (!right.version) return -1;
    const length = Math.max(left.version.length, right.version.length);
    for (let index = 0; index < length; index += 1) {
      const x = left.version[index] ?? 0;
      const y = right.version[index] ?? 0;
      if (x !== y) return y - x;
    }
  }
  if (left.dated !== right.dated && (left.dated !== null || right.dated !== null)) {
    if (left.dated === null) return -1;
    if (right.dated === null) return 1;
    if (left.dated !== right.dated) return right.dated - left.dated;
  }
  return naturalCompare(a, b);
}
