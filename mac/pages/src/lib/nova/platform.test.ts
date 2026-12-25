import { afterEach, describe, expect, it } from "vitest";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { deviceName, fullScreenShortcut, isMac, shortcut, shortcutText, usePlatform } from "./platform";

const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");

function setNavigator(platform: string, userAgent = "") {
  Object.defineProperty(navigator, "platform", { configurable: true, value: platform });
  Object.defineProperty(navigator, "userAgent", { configurable: true, value: userAgent });
}

afterEach(() => {
  if (originalPlatform) Object.defineProperty(navigator, "platform", originalPlatform);
  else Reflect.deleteProperty(navigator, "platform");
  if (originalUserAgent) Object.defineProperty(navigator, "userAgent", originalUserAgent);
  else Reflect.deleteProperty(navigator, "userAgent");
});

describe("platform detection", () => {
  it("detects a Mac from platform or user agent and is false otherwise", () => {
    setNavigator("", "Mozilla/5.0 (Windows NT 10.0)");
    expect(isMac()).toBe(false);
    setNavigator("MacIntel", "");
    expect(isMac()).toBe(true);
    setNavigator("", "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)");
    expect(isMac()).toBe(true);
  });

  it("names the person's own computer", () => {
    setNavigator("", "Mozilla/5.0 (Windows NT 10.0)");
    expect(deviceName()).toBe("this PC");
    setNavigator("MacIntel");
    expect(deviceName()).toBe("this Mac");
    expect(deviceName(false)).toBe("this PC");
  });
});

describe("shortcut", () => {
  it("leaves Windows shortcuts unchanged", () => {
    setNavigator("", "Mozilla/5.0 (Windows NT 10.0)");
    expect(shortcut("Ctrl+F9")).toBe("Ctrl+F9");
    expect(shortcut("Ctrl+Shift+X")).toBe("Ctrl+Shift+X");
    expect(shortcutText("Press Ctrl+F5 stats")).toBe("Press Ctrl+F5 stats");
  });

  it("turns stream-window F-key shortcuts into their letter on Mac, with the F key second", () => {
    setNavigator("MacIntel");
    expect(shortcut("Ctrl+F9")).toBe("⌃⌥⇧Q");
    expect(shortcut("Ctrl+F5")).toBe("⌃⌥⇧S");
    expect(shortcut("Ctrl+F10")).toBe("⌃⌥⇧X");
    expect(fullScreenShortcut("Ctrl+F9")).toBe("⌃ fn F9");
    expect(fullScreenShortcut("Ctrl+Shift+X")).toBeNull();
    expect(fullScreenShortcut("Ctrl+F9", false)).toBeNull();
    expect(shortcut("Ctrl+Alt+N")).toBe("⌃⌥N");
    expect(shortcut("Ctrl+Alt+Shift+Q")).toBe("⌃⌥⇧Q");
  });

  it("turns in-launcher Ctrl+Shift shortcuts into Command+Shift on Mac", () => {
    setNavigator("MacIntel");
    expect(shortcut("Ctrl+Shift+X")).toBe("⌘⇧X");
    expect(shortcut("Ctrl+Shift+R")).toBe("⌘⇧R");
    expect(shortcut("Ctrl+Shift+P")).toBe("⌘⇧P");
    expect(shortcut("Ctrl+Shift+S")).toBe("⌘⇧S");
    expect(shortcut("Ctrl+F9", false)).toBe("Ctrl+F9");
  });

  it("replaces shortcut hints inside a sentence on Mac", () => {
    expect(shortcutText("In-stream callouts: Ctrl+F5 stats, Ctrl+F8 overlay, F10 fullscreen.", true)).toBe(
      "In-stream callouts: ⌃⌥⇧S stats, ⌃⌥⇧Z overlay, F10 fullscreen.",
    );
    expect(shortcutText("Press Ctrl+Shift+X again", true)).toBe("Press ⌘⇧X again");
  });

  it("uses the server snapshot for usePlatform during server render", () => {
    setNavigator("MacIntel");
    const Probe = () => createElement("span", null, usePlatform() ? "mac" : "pc");
    expect(renderToStaticMarkup(createElement(Probe))).toBe("<span>pc</span>");
  });
});
