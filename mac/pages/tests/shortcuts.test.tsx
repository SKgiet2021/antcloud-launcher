import { readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation } from "react-router-dom";

const h = vi.hoisted(() => ({
  state: {} as Record<string, unknown>,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
  requestStop: vi.fn(),
  takeScreenshot: vi.fn(async () => "/shot.png"),
  setMiniStream: vi.fn(async () => {}),
  saveReplay: vi.fn(async () => {}),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/nova/useNova")>()),
  useNova: () => h.state,
  nova: { connect: vi.fn(), setSettings: vi.fn(), takeScreenshot: h.takeScreenshot, setMiniStream: h.setMiniStream, saveReplay: h.saveReplay },
  toast: h.toast,
}));
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: h.requestStop,
}));

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { NativeCommands } from "@/components/nova/NativeCommands";
import { Recorder } from "@/components/nova/Recorder";
import { fullScreenShortcut, shortcut } from "@/lib/nova/platform";
import { HOTKEYS } from "@/lib/nova/types";
import { defaultSettings } from "@/lib/nova/assemble";

const mac = (path: string) => readFileSync(join(__dirname, "../..", path), "utf8");

let root: Root | null = null;
const original = {
  platform: Object.getOwnPropertyDescriptor(navigator, "platform"),
  userAgent: Object.getOwnPropertyDescriptor(navigator, "userAgent"),
};

beforeEach(() => {
  vi.clearAllMocks();
  Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
  h.state = {
    demo: false,
    hydrated: true,
    plan: null,
    remaining: 100,
    recording: null,
    snapshot: { state: "Streaming", reconnectOffered: false },
    settings: { ...defaultSettings(), reduceMotion: false },
    client: { version: "1.0.0", hash: "abc" },
    flags: {},
  };
});

afterEach(() => {
  if (root) act(() => root!.unmount());
  root = null;
  document.body.innerHTML = "";
  if (original.platform) Object.defineProperty(navigator, "platform", original.platform);
  else Reflect.deleteProperty(navigator, "platform");
});

async function render() {
  root = createRoot(document.body.appendChild(document.createElement("div")));
  await act(async () =>
    root!.render(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    ),
  );
}

async function renderCommands() {
  root = createRoot(document.body.appendChild(document.createElement("div")));
  await act(async () =>
    root!.render(
      <MemoryRouter>
        <NativeCommands />
      </MemoryRouter>,
    ),
  );
}

const press = (init: KeyboardEventInit) =>
  act(async () => {
    window.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ...init }));
  });

describe("Escape", () => {
  const Where = () => <p id="where">{useLocation().pathname}</p>;
  const at = () => document.getElementById("where")!.textContent;

  it("leaves a page only when no dialog is open on it", async () => {
    root = createRoot(document.body.appendChild(document.createElement("div")));
    await act(async () =>
      root!.render(
        <MemoryRouter initialEntries={["/settings"]}>
          <GlobalLayer />
          <Where />
        </MemoryRouter>,
      ),
    );
    const dialog = document.body.appendChild(document.createElement("div"));
    dialog.setAttribute("aria-modal", "true");
    await press({ key: "Escape" });
    expect(at()).toBe("/settings");
    dialog.remove();
    await press({ key: "Escape" });
    expect(at()).toBe("/");
  });
});

/** Every row of the open sheet: what it does, then its keys. */
const rows = () =>
  [...document.querySelectorAll('[role="dialog"] tr')].map((row) =>
    [...row.querySelectorAll("th, td")].map((cell) => cell.textContent?.trim() ?? ""),
  );

describe("the shortcuts on a Mac are the real ones", () => {
  it("knows the same letter for each F key as the stream window", () => {
    const keyboard = mac("stream/app/streaming/input/keyboard.cpp");
    const input = mac("stream/app/streaming/input/input.cpp");
    const letters = new Map(
      [...input.matchAll(/\[(KeyCombo\w+)\]\.keyCode = SDLK_(\w);/g)].map((m) => [m[1], m[2].toUpperCase()]),
    );
    const fKeys = [...keyboard.matchAll(/sym == SDLK_(F\d+)[^{]*\{\s*performSpecialKeyCombo\((KeyCombo\w+)\)/g)];
    expect(fKeys.length).toBe(9);
    for (const [, fKey, combo] of fKeys) {
      expect(shortcut(`Ctrl+${fKey}`), fKey).toBe(`⌃⌥⇧${letters.get(combo)}`);
      expect(fullScreenShortcut(`Ctrl+${fKey}`)).toBe(`⌃ fn ${fKey}`);
      expect(HOTKEYS.some((hotkey) => hotkey.keys === `Ctrl+${fKey}`), `${fKey} is in the list`).toBe(true);
    }
  });

  it("shows both ways in the sheet, and leaving the stream only once", async () => {
    await render();
    await press({ key: "/", metaKey: true });
    const all = rows();
    expect(all).toContainEqual(["Leave the stream", "⌃⌥⇧Q", "⌃ fn F9"]);
    expect(all).toContainEqual(["Close the connection warning", "⌃⌥⇧W", "⌃ fn F4"]);
    expect(all.filter((row) => row.includes("⌃⌥⇧Q"))).toHaveLength(1);
  });

  it("lists the small stream shortcut with the same letter the stream takes", async () => {
    const input = mac("stream/app/streaming/input/input.cpp");
    const keyboard = mac("stream/app/streaming/input/keyboard.cpp");
    const letter = input.match(/\[KeyComboToggleMini\]\.keyCode = SDLK_(\w);/)?.[1]?.toUpperCase();
    expect(letter).toBe("P");
    expect(keyboard).toContain("performSpecialKeyCombo(KeyComboToggleMini)");
    expect(HOTKEYS).toContainEqual({ keys: "Ctrl+Alt+Shift+P", label: "Small stream on or off", macOnly: true });
    expect(shortcut("Ctrl+Alt+Shift+P")).toBe("⌃⌥⇧P");
    await render();
    await press({ key: "/", metaKey: true });
    expect(rows()).toContainEqual(["Small stream on or off", "⌃⌥⇧P", ""]);
  });

  it("keeps both Alt bits and accepts either side of each modifier while watching", () => {
    const keyboard = mac("stream/app/streaming/input/keyboard.cpp");
    expect(keyboard).toContain("const Uint16 mods = event->keysym.mod;");
    expect(keyboard).toContain("ctrlAltShift = (mods & KMOD_CTRL) && (mods & KMOD_ALT) && (mods & KMOD_SHIFT)");
    expect(keyboard).toMatch(/ctrlAltShift && pressed\(SDLK_r, SDL_SCANCODE_R\)\) \{\s*performSpecialKeyCombo\(KeyComboSaveReplay\)/);
    expect(keyboard).toContain("ctrlAltShift && pressed(SDLK_p, SDL_SCANCODE_P)");
  });

  it("keeps the small stream shortcut off Windows", async () => {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    await render();
    await press({ key: "F1" });
    expect(rows().some((row) => row[0] === "Small stream on or off")).toBe(false);
  });

  it("lists the system-wide Vega shortcut on a Mac", async () => {
    await render();
    await press({ key: "/", metaKey: true });
    expect(rows()).toContainEqual(["Ask Vega to do something", "⌃⌥Space"]);
  });

  it("keeps the system-wide Vega shortcut off Windows", async () => {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    await render();
    await press({ key: "F1" });
    expect(rows().some((row) => row[0] === "Ask Vega to do something")).toBe(false);
    expect(rows().some((row) => row[1] === "⌃⌥Space")).toBe(false);
  });

  it("turns the small stream on and off from the menu", async () => {
    h.state.snapshot = { state: "Streaming", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "small-stream" })),
    );
    expect(h.setMiniStream).toHaveBeenLastCalledWith(true);
  });

  it("turns the small stream back from the menu when it is on", async () => {
    h.state.snapshot = { state: "Streaming", reconnectOffered: false, miniStream: true };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "small-stream" })),
    );
    expect(h.setMiniStream).toHaveBeenLastCalledWith(false);
  });

  it("ignores the small stream menu command off Mac", async () => {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    h.state.snapshot = { state: "Streaming", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "small-stream" })),
    );
    expect(h.setMiniStream).not.toHaveBeenCalled();
  });

  it("ignores the small stream menu command without an open stream", async () => {
    h.state.snapshot = { state: "KeepAlive", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "small-stream" })),
    );
    expect(h.setMiniStream).not.toHaveBeenCalled();
  });

  it("saves an instant replay from the menu", async () => {
    h.state.snapshot = { state: "Streaming", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "save-replay" })),
    );
    expect(h.saveReplay).toHaveBeenCalledTimes(1);
  });

  it("ignores the replay menu command off Mac", async () => {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "Win32" });
    h.state.snapshot = { state: "Streaming", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "save-replay" })),
    );
    expect(h.saveReplay).not.toHaveBeenCalled();
  });

  it("ignores the replay menu command without an open stream", async () => {
    h.state.snapshot = { state: "KeepAlive", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () =>
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "save-replay" })),
    );
    expect(h.saveReplay).not.toHaveBeenCalled();
  });

  it("says when the replay could not be saved", async () => {
    h.saveReplay.mockRejectedValueOnce(new Error("Instant replay is off. Turn it on in Settings, Recording."));
    h.state.snapshot = { state: "Streaming", reconnectOffered: false, miniStream: false };
    await renderCommands();
    await act(async () => {
      window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "save-replay" }));
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
    expect(h.toast.error).toHaveBeenCalledWith(
      "Replay not saved",
      "Instant replay is off. Turn it on in Settings, Recording.",
    );
  });

  it("names every shortcut of the menu bar as the menu does", async () => {
    const menu = mac("app/Sources/Antcloud/MenuBuilder.swift");
    const symbols: Record<string, string> = { control: "⌃", option: "⌥", command: "⌘", shift: "⇧" };
    const labels: Record<string, RegExp> = {
      home: /Home/,
      history: /History/,
      speedTest: /Speed test/,
      logs: /Logs/,
      settings: /Settings/,
      showStream: /the stream/,
      stop: /Stop your PC/,
      sendClipboard: /copied text/,
      record: /Start or stop recording/,
      pause: /Pause or resume recording/,
      screenshot: /Screenshot/,
      shortcuts: /this list/,
    };
    await render();
    await press({ key: "/", metaKey: true });
    const all = rows();
    const commands = [
      ...menu.matchAll(/command\(\.(\w+), appDelegate, key: "(.)"(?:, modifiers: \[([^\]]+)\])?\)/g),
    ];
    expect(commands.length).toBeGreaterThanOrEqual(11);
    for (const [, command, key, modifiers = ".command"] of commands) {
      const held = modifiers.split(",").map((part) => symbols[part.trim().slice(1)]);
      const keys = held.join("") + key.toUpperCase();
      const row = all.find((cells) => cells.slice(1).some((cell) => cell.split(" ").includes(keys)));
      expect(row, `${keys} (${command}) is in the sheet`).toBeTruthy();
      const place = row![1].split(" ").indexOf(keys);
      const names = row![0].split(", ");
      expect(names.length > 1 && row![1].includes(" ") ? names[place] : row![0], keys).toMatch(labels[command]);
    }
  });

  it("asks before Command-Shift-X stops the PC, like the menu", async () => {
    await render();
    await press({ key: "x", metaKey: true, shiftKey: true });
    expect(h.requestStop).toHaveBeenCalledExactlyOnceWith({ ask: true });
    expect(h.toast.warn).not.toHaveBeenCalled();
  });

  // The Mac's web view names the plain letter while Control is held, others the sign.
  const stream = (letter: string, key = letter) =>
    press({ key, code: `Key${letter}`, ctrlKey: true, altKey: true, shiftKey: true });

  it("switches the numbers and the microphone with the same letters as in the stream", async () => {
    const toggled = vi.fn();
    const command = vi.fn((event: Event) => (event as CustomEvent).detail);
    window.addEventListener("nova-toggle-stats", toggled);
    window.addEventListener("nova-native-command", command);
    await render();
    await stream("S");
    await stream("S", "Í");
    await stream("M");
    window.removeEventListener("nova-toggle-stats", toggled);
    window.removeEventListener("nova-native-command", command);
    expect(toggled).toHaveBeenCalledTimes(2);
    expect(command.mock.results.map((result) => result.value)).toEqual(["microphone"]);
  });

  it("does not take full screen (X) for stopping the PC, or the numbers (S) for a screenshot", async () => {
    await render();
    await act(async () => {
      const box = document.body.appendChild(document.createElement("div"));
      root!.unmount();
      root = createRoot(box);
      root.render(
        <MemoryRouter>
          <GlobalLayer />
          <Recorder />
        </MemoryRouter>,
      );
    });
    await stream("X");
    await stream("S");
    expect(h.requestStop).not.toHaveBeenCalled();
    expect(h.takeScreenshot).not.toHaveBeenCalled();
    await press({ key: "s", code: "KeyS", metaKey: true, shiftKey: true });
    expect(h.takeScreenshot).toHaveBeenCalledTimes(1);
  });
});
