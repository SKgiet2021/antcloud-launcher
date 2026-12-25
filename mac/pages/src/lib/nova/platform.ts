"use client";

import { useSyncExternalStore } from "react";

/** True in a Mac browser or WKWebView. False during server render. */
export function isMac(): boolean {
  if (typeof window === "undefined" || typeof navigator === "undefined") return false;
  const platform = navigator.platform ?? "";
  const userAgent = navigator.userAgent ?? "";
  return /Mac/i.test(platform) || /Mac/i.test(userAgent);
}

/** True inside the Mac app itself, where the page draws the title bar. */
export function inMacApp(): boolean {
  return typeof window !== "undefined" && window.location.protocol === "antcloud:";
}

/** Asks the Mac app for something the engine has no part in. */
export function askMacApp(method: string, payload?: unknown): void {
  if (!inMacApp()) return;
  const bridge = (window as unknown as { nova?: { invoke?: (m: string, p?: unknown) => Promise<unknown> } }).nova;
  void bridge?.invoke?.(method, payload)?.catch?.(() => {});
}

/** The person's own computer, never the cloud PC. */
export function deviceName(mac = isMac()): string {
  return mac ? "this Mac" : "this PC";
}

/** What a shortcut does, in the words of the computer it is used on. */
export function hotkeyLabel(hotkey: { label: string; macLabel?: string }, mac = isMac()): string {
  return (mac && hotkey.macLabel) || hotkey.label.replace("this PC", deviceName(mac));
}

const LAUNCHER_SHIFT_KEYS = new Set(["X", "R", "P", "S"]);

const MODIFIER_SYMBOL: Record<string, string> = {
  Ctrl: "⌃",
  Control: "⌃",
  Alt: "⌥",
  Option: "⌥",
  Shift: "⇧",
  Meta: "⌘",
  Cmd: "⌘",
  Command: "⌘",
};

/** The letter that does the same as an F key of the stream window. In a window
 *  macOS keeps most of the F keys for itself; the letters work everywhere. */
const STREAM_LETTERS: Record<string, string> = {
  F2: "M",
  F3: "K",
  F4: "W",
  F5: "S",
  F6: "V",
  F7: "D",
  F8: "Z",
  F9: "Q",
  F10: "X",
};

/** The second way to press a shortcut of the stream window, or null. */
export function fullScreenShortcut(combo: string, mac = isMac()): string | null {
  const key = combo.replace("Ctrl+", "");
  return mac && combo.startsWith("Ctrl+") && key in STREAM_LETTERS ? `⌃ fn ${key}` : null;
}

/**
 * A shortcut hint for the current platform. Windows keeps its exact text.
 * On Mac, the F keys of the stream window become their letter, and the
 * launcher's own Ctrl+Shift+X/R/P/S keys become Command+Shift.
 */
export function shortcut(combo: string, mac = isMac()): string {
  if (!mac) return combo;
  const parts = combo.split("+");
  if (parts.length < 2) return combo;
  const key = parts[parts.length - 1];
  const modifiers = parts.slice(0, -1);
  const hasCtrl = modifiers.includes("Ctrl") || modifiers.includes("Control");
  const hasMeta = modifiers.includes("Meta") || modifiers.includes("Cmd") || modifiers.includes("Command");
  const hasShift = modifiers.includes("Shift");

  if (
    modifiers.length === 2 &&
    hasShift &&
    (hasCtrl || hasMeta) &&
    LAUNCHER_SHIFT_KEYS.has(key.toUpperCase())
  ) {
    return `⌘⇧${key.toUpperCase()}`;
  }

  if (fullScreenShortcut(combo, mac)) return `⌃⌥⇧${STREAM_LETTERS[key]}`;

  const symbols = modifiers.map((part) => MODIFIER_SYMBOL[part] ?? part).join("");
  return `${symbols}${key}`;
}

/** Replace shortcut hints inside a sentence, for Mac only. */
export function shortcutText(text: string, mac = isMac()): string {
  if (!mac) return text;
  return text.replace(/Ctrl(?:\+(?:Alt|Shift|Meta|Cmd))*(?:\+F\d+|\+[A-Za-z0-9])/g, (match) =>
    shortcut(match, true),
  );
}

const subscribeNoop = () => () => {};
const getServerSnapshot = () => false;

/** Hydration-safe platform value for components. False on the server. */
export function usePlatform(): boolean {
  return useSyncExternalStore(subscribeNoop, isMac, getServerSnapshot);
}
