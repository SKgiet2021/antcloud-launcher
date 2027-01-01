"use client";

import { useSyncExternalStore } from "react";
import type { RecordingPhase, SessionState } from "@/lib/nova/types";

export const DESKTOP_ALERTS_STORAGE_KEY = "nova.desktopAlerts.v1";
export const DESKTOP_ALERT_KINDS = ["ready", "failed", "low", "lost", "done", "test"] as const;

export type DesktopAlertKind = (typeof DESKTOP_ALERT_KINDS)[number];
export type DesktopAlertEventKind = Exclude<DesktopAlertKind, "test" | "failed">;

/** The switch in Settings that turns each alert on or off. */
export function alertSwitch(kind: Exclude<DesktopAlertKind, "test">): DesktopAlertEventKind {
  return kind === "failed" ? "ready" : kind;
}

export interface DesktopAlertPreferences {
  enabled: boolean;
  events: Record<DesktopAlertEventKind, boolean>;
}

export const DEFAULT_DESKTOP_ALERT_PREFERENCES: DesktopAlertPreferences = {
  enabled: false,
  events: { ready: true, low: true, lost: true, done: true },
};

export interface DesktopAlertSignals {
  state: SessionState;
  /** Why the stream dropped while its PC stays on; null when nothing went wrong. */
  streamFailure?: string | null;
  leftMinutes: number | null;
  recordingState: RecordingPhase | null;
  recordingFilePath: string | null;
  recordingError: string | null;
}

export type DesktopAlertSendResult =
  | { ok: true }
  | { ok: false; reason: "demo" | "unsupported" | "rejected" | "error" };

const DESKTOP_ALERTS_CHANGE_EVENT = "nova-desktop-alerts-change";
let cachedRaw: string | null = null;
let cachedPreferences: DesktopAlertPreferences = DEFAULT_DESKTOP_ALERT_PREFERENCES;

function localStore(): Storage | null {
  try {
    return typeof window === "undefined" ? null : window.localStorage;
  } catch {
    return null;
  }
}

function readRaw(): string | null {
  try {
    return localStore()?.getItem(DESKTOP_ALERTS_STORAGE_KEY) ?? null;
  } catch {
    return null;
  }
}

function normalizePreferences(value: unknown): DesktopAlertPreferences {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return {
      enabled: false,
      events: { ...DEFAULT_DESKTOP_ALERT_PREFERENCES.events },
    };
  }
  const source = value as { enabled?: unknown; events?: unknown };
  const sourceEvents =
    source.events && typeof source.events === "object" && !Array.isArray(source.events)
      ? (source.events as Record<string, unknown>)
      : {};
  const eventValue = (key: DesktopAlertEventKind) =>
    typeof sourceEvents[key] === "boolean" ? sourceEvents[key] : true;
  return {
    enabled: typeof source.enabled === "boolean" ? source.enabled : false,
    events: {
      ready: eventValue("ready"),
      low: eventValue("low"),
      lost: eventValue("lost"),
      done: eventValue("done"),
    },
  };
}

function parseRaw(raw: string | null): DesktopAlertPreferences {
  if (!raw) return normalizePreferences(null);
  try {
    return normalizePreferences(JSON.parse(raw));
  } catch {
    return normalizePreferences(null);
  }
}

function getPreferencesSnapshot(): DesktopAlertPreferences {
  const raw = readRaw();
  if (raw === cachedRaw) return cachedPreferences;
  cachedRaw = raw;
  cachedPreferences = parseRaw(raw);
  return cachedPreferences;
}

function subscribePreferences(listener: () => void): () => void {
  if (typeof window === "undefined") return () => undefined;
  const onLocalChange = () => listener();
  const onStorage = (event: StorageEvent) => {
    if (event.key === null || event.key === DESKTOP_ALERTS_STORAGE_KEY) listener();
  };
  window.addEventListener(DESKTOP_ALERTS_CHANGE_EVENT, onLocalChange);
  window.addEventListener("storage", onStorage);
  return () => {
    window.removeEventListener(DESKTOP_ALERTS_CHANGE_EVENT, onLocalChange);
    window.removeEventListener("storage", onStorage);
  };
}

export function useDesktopAlertPreferences(): DesktopAlertPreferences {
  return useSyncExternalStore(
    subscribePreferences,
    getPreferencesSnapshot,
    () => DEFAULT_DESKTOP_ALERT_PREFERENCES,
  );
}

export function saveDesktopAlertPreferences(next: DesktopAlertPreferences): boolean {
  const normalized = normalizePreferences(next);
  const store = localStore();
  if (!store) return false;
  try {
    const raw = JSON.stringify(normalized);
    store.setItem(DESKTOP_ALERTS_STORAGE_KEY, raw);
    cachedRaw = raw;
    cachedPreferences = normalized;
    window.dispatchEvent(new Event(DESKTOP_ALERTS_CHANGE_EVENT));
    return true;
  } catch {
    return false;
  }
}

function notificationBridge(): { invoke: (...args: unknown[]) => unknown; owner: object } | null {
  if (typeof window === "undefined") return null;
  try {
    const owner = (window as unknown as { nova?: unknown }).nova;
    if (!owner || typeof owner !== "object") return null;
    const invoke = (owner as { invoke?: unknown }).invoke;
    if (typeof invoke !== "function") return null;
    return { invoke: invoke as (...args: unknown[]) => unknown, owner };
  } catch {
    return null;
  }
}

export function desktopNotificationBridgeAvailable(): boolean {
  return notificationBridge() !== null;
}

export async function sendDesktopNotification(
  kind: DesktopAlertKind,
  options?: { demo?: boolean },
): Promise<DesktopAlertSendResult> {
  if (options?.demo) return { ok: false, reason: "demo" };
  if (!(DESKTOP_ALERT_KINDS as readonly string[]).includes(kind)) {
    return { ok: false, reason: "rejected" };
  }
  const bridge = notificationBridge();
  if (!bridge) return { ok: false, reason: "unsupported" };
  try {
    const response = (await bridge.invoke.call(bridge.owner, "desktop.notify", { kind })) as
      | { ok?: unknown }
      | null
      | undefined;
    return response?.ok === true ? { ok: true } : { ok: false, reason: "rejected" };
  } catch {
    return { ok: false, reason: "error" };
  }
}

function recordingSaved(signals: DesktopAlertSignals): boolean {
  return (
    signals.recordingState === "Idle" &&
    !signals.recordingError &&
    typeof signals.recordingFilePath === "string" &&
    signals.recordingFilePath.trim().length > 0
  );
}

/** Alerts are emitted only for real edges after hydration, never on render. */
export function desktopAlertKindsBetween(
  previous: DesktopAlertSignals,
  current: DesktopAlertSignals,
): Exclude<DesktopAlertKind, "test">[] {
  const kinds: Exclude<DesktopAlertKind, "test">[] = [];

  if (
    previous.state !== "Ready" &&
    previous.state !== "Streaming" &&
    current.state === "Ready"
  ) {
    kinds.push("ready");
  }

  // Someone who waits in another app must hear this too. A start they cancel
  // goes to Cooldown, or from the waiting line straight to Idle.
  const starting = previous.state === "Starting" || previous.state === "Booting";
  if (
    (starting && current.state === "Error") ||
    (previous.state === "Booting" && current.state === "Idle")
  ) {
    kinds.push("failed");
  }

  if (
    previous.leftMinutes != null &&
    current.leftMinutes != null &&
    previous.leftMinutes > 10 &&
    current.leftMinutes <= 10
  ) {
    kinds.push("low");
  }

  // A stream the user hides has no failure, and a PC they stop goes to Cooldown:
  // Idle straight after a session means it ended without them. Once a failure
  // was announced, the end of the kept PC is not news a second time.
  const live = previous.state === "Streaming" || previous.state === "KeepAlive";
  if (
    (previous.state === "Streaming" &&
      (current.state === "Error" || current.state === "Ready")) ||
    (previous.state === "KeepAlive" && current.state === "Error" && !previous.streamFailure) ||
    (live && current.state === "Idle" && !previous.streamFailure) ||
    (current.state === "KeepAlive" && !previous.streamFailure && !!current.streamFailure)
  ) {
    kinds.push("lost");
  }

  const wasRecording =
    previous.recordingState === "Recording" ||
    previous.recordingState === "Paused" ||
    previous.recordingState === "Finalizing";
  if (wasRecording && recordingSaved(current)) {
    kinds.push("done");
  }

  return kinds;
}