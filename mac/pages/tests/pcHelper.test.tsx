import { readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import { CLIPBOARD_HOTKEY, type SessionState } from "@/lib/nova/types";
import { shortcut } from "@/lib/nova/platform";
import { HELPER_INSTALL_LINE, HELPER_REMOVE_LINE } from "@/lib/nova/helperInstall";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    createClipboardPasteCommand: vi.fn((text?: string) => ({ hotkey: "Ctrl+F6", text })),
    pasteToVm: vi.fn(async (_text?: string) => ({ ok: true })),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { GamesScreen } from "@/components/nova/screens/GamesScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");
const originalClipboard = Object.getOwnPropertyDescriptor(navigator, "clipboard");
const clipboardWrite = vi.fn();
const dialogPrototype = HTMLDialogElement.prototype as unknown as { showModal?: () => void };
const originalShowModal = Object.getOwnPropertyDescriptor(dialogPrototype, "showModal");

const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

function setPlatform(platform: "mac" | "win") {
  Object.defineProperty(navigator, "platform", {
    configurable: true,
    value: platform === "mac" ? "MacIntel" : "Win32",
  });
  Object.defineProperty(navigator, "userAgent", {
    configurable: true,
    value:
      platform === "mac"
        ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)"
        : "Mozilla/5.0 (Windows NT 10.0; Win64; x64)",
  });
}

function resetState(overrides: Partial<NovaState> = {}) {
  mocks.state = {
    ...baseState,
    demo: false,
    hydrated: true,
    snapshot: { ...baseState.snapshot, state: "Streaming" },
    ...overrides,
  };
}

async function cleanup() {
  if (root) {
    await act(async () => root?.unmount());
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
  delete (window as unknown as { nova?: unknown }).nova;
}

async function open(status: unknown, options: { stream?: SessionState; path?: string } = {}) {
  const bridge = new FakeBridge();
  bridge.responses.set("link.status", status);
  (window as unknown as { nova?: unknown }).nova = bridge;
  resetState({ snapshot: { ...baseState.snapshot, state: options.stream ?? "Streaming" } });
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter initialEntries={[options.path ?? "/settings?section=helper"]}>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await tick();
  });
  return bridge;
}

const steps = () => [...container!.querySelectorAll<HTMLLIElement>("ol.set-steps > li")];
const stepText = (step: Element) => step.querySelector(".set-step-state")?.textContent;
const button = (label: string) =>
  [...container!.querySelectorAll<HTMLButtonElement>("button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  localStorage.clear();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.nova.createClipboardPasteCommand.mockReset();
  mocks.nova.createClipboardPasteCommand.mockImplementation((text?: string) => ({
    hotkey: "Ctrl+F6",
    text,
  }));
  mocks.nova.pasteToVm.mockReset();
  mocks.nova.pasteToVm.mockResolvedValue({ ok: true });
  clipboardWrite.mockReset();
  clipboardWrite.mockResolvedValue(undefined);
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: { writeText: clipboardWrite },
  });
  // jsdom has no dialogs.
  Object.defineProperty(dialogPrototype, "showModal", {
    configurable: true,
    value(this: HTMLDialogElement) {
      this.setAttribute("open", "");
    },
  });
  setPlatform("mac");
});

afterEach(async () => {
  vi.useRealTimers();
  await cleanup();
  if (originalShowModal) Object.defineProperty(dialogPrototype, "showModal", originalShowModal);
  else delete dialogPrototype.showModal;
  if (originalPlatform) Object.defineProperty(navigator, "platform", originalPlatform);
  else Reflect.deleteProperty(navigator, "platform");
  if (originalUserAgent) Object.defineProperty(navigator, "userAgent", originalUserAgent);
  else Reflect.deleteProperty(navigator, "userAgent");
  if (originalClipboard) Object.defineProperty(navigator, "clipboard", originalClipboard);
  else Reflect.deleteProperty(navigator, "clipboard");
});

describe("PC helper setup", () => {
  it.each([
    ["connected", true, true, true],
    ["waiting", true, false, false],
    ["sign-in", false, false, false],
    ["error", false, false, false],
    ["off", false, false, false],
  ])("shows the done state of each step for %s", async (state, one, two, three) => {
    await open({ available: true, state, canSignIn: false });
    expect(steps()).toHaveLength(3);
    expect(steps().map(stepText)).toEqual([
      one ? "Done" : "To do",
      two ? "Done" : "To do",
      three ? "Done" : "To do",
    ]);
  });

  it("does not call the first step done while the link is still starting", async () => {
    await open({ available: true, state: "starting", canSignIn: false });
    expect(steps().map(stepText)).toEqual(["Checking", "To do", "To do"]);
    expect(button("Sign in")!.disabled).toBe(true);
    expect(steps()[0].textContent).toContain("Getting ready");
  });

  it("offers no sign-in once this Mac is signed in", async () => {
    await open({ available: true, state: "waiting", canSignIn: false });
    expect(button("Sign in")).toBeUndefined();
    expect(steps()[0].textContent).toContain("This Mac is signed in");
  });

  it("names the account of this Mac, so the PC can get the same one", async () => {
    await open({ available: true, state: "waiting", canSignIn: false, account: "friend@example.com" });
    expect(steps()[0].textContent).toContain("signed in as friend@example.com");
    expect(steps()[2].textContent).toContain("friend@example.com");
  });

  it("leaves out the account when an older helper does not report one", async () => {
    await open({ available: true, state: "waiting", canSignIn: false });
    expect(steps()[0].textContent).toContain("This Mac is signed in.");
    expect(steps()[0].textContent).not.toContain("signed in as");
    expect(steps()[2].textContent).not.toContain("Use ");
  });

  it("lets this Mac change to another account, after asking", async () => {
    await open({ available: true, state: "connected", canSignIn: false });
    const bridge = (window as unknown as { nova: FakeBridge }).nova;
    const press = async (answer: string) => {
      await act(async () => {
        button("Use another account")!.click();
        await tick(10);
      });
      const dialog = document.querySelector("dialog.nova-confirm-dialog")!;
      const choice = [...dialog.querySelectorAll("button")].find((b) => b.textContent === answer);
      await act(async () => {
        choice!.click();
        await tick(10);
      });
    };

    await press("Cancel");
    expect(bridge.invoked("link.signOut")).toHaveLength(0);
    expect(steps().map(stepText)).toEqual(["Done", "Done", "Done"]);

    await press("Sign out");
    expect(bridge.invoked("link.signOut")).toHaveLength(1);
    // The PC may still have the old account, so its steps are open again.
    expect(localStorage.getItem("nova.helper.connected")).toBeNull();
  });

  it("says so when the sign-out did not work, and keeps the setup", async () => {
    const bridge = await open({ available: true, state: "connected", canSignIn: false });
    bridge.failures.set("link.signOut", new Error("failed"));
    await act(async () => {
      button("Use another account")!.click();
      await tick(10);
    });
    await act(async () => {
      [...document.querySelectorAll<HTMLButtonElement>("dialog button")]
        .find((b) => b.textContent === "Sign out")!
        .click();
      await tick(10);
    });
    expect(mocks.toast.error).toHaveBeenCalledWith("This Mac is still signed in", "Wait a few seconds and try again.");
    expect(localStorage.getItem("nova.helper.connected")).toBe("1");
    expect(steps()[1].textContent).not.toContain("old account");
  });

  it("offers the remove line first after this Mac changes account", async () => {
    const bridge = await open({ available: true, state: "waiting", canSignIn: false, account: "new@example.com" });
    await act(async () => {
      button("Use another account")!.click();
      await tick(10);
    });
    await act(async () => {
      [...document.querySelectorAll<HTMLButtonElement>("dialog button")]
        .find((b) => b.textContent === "Sign out")!
        .click();
      await tick(10);
    });
    expect(bridge.invoked("link.signOut")).toHaveLength(1);
    expect(localStorage.getItem("nova.helper.accountChanged")).toBe("1");
    const step = steps()[1];
    expect(step.textContent).toContain("Your PC still has the old account");
    expect(step.textContent).toContain("Type the remove line first, then the install line");
    const actionLabels = () =>
      [...steps()[1].querySelectorAll<HTMLButtonElement>(".set-step-actions button")].map((b) =>
        b.textContent?.trim(),
      );
    expect(actionLabels()).toEqual(["Type the remove line", "Type the install line"]);

    await act(async () => {
      steps()[1].querySelectorAll<HTMLButtonElement>(".set-step-actions button")[0].click();
      await tick(10);
    });
    expect(mocks.nova.pasteToVm).toHaveBeenCalledExactlyOnceWith(HELPER_REMOVE_LINE);
    expect(localStorage.getItem("nova.helper.accountChanged")).toBeNull();
    expect(steps()[1].textContent).not.toContain("old account");
    expect(actionLabels()).toEqual(["Type the install line"]);
  });

  it("keeps the old-account hint after the pane is opened again", async () => {
    await open({ available: true, state: "waiting", canSignIn: false });
    await act(async () => {
      button("Use another account")!.click();
      await tick(10);
    });
    await act(async () => {
      [...document.querySelectorAll<HTMLButtonElement>("dialog button")]
        .find((b) => b.textContent === "Sign out")!
        .click();
      await tick(10);
    });
    expect(steps()[1].textContent).toContain("Your PC still has the old account");
    await cleanup();
    await open({ available: true, state: "waiting", canSignIn: false, account: "new@example.com" });
    expect(steps()[1].textContent).toContain("Your PC still has the old account");
    expect([...steps()[1].querySelectorAll<HTMLButtonElement>(".set-step-actions button")].map((b) => b.textContent?.trim())).toEqual([
      "Type the remove line",
      "Type the install line",
    ]);
  });

  it.each([
    [{ available: false, state: "off", canSignIn: false }, "newest version"],
    [{ available: true, state: "off", canSignIn: false }, "quit Antcloud and open it again"],
    [{ available: true, state: "error", canSignIn: false }, "Check the internet on this Mac"],
    [{ available: true, state: "error", canSignIn: false, detail: null }, "Check the internet on this Mac"],
    [{ available: true, state: "sign-in", canSignIn: false }, "approve this Mac"],
  ])("says why the sign-in cannot open: %j", async (status, words) => {
    await open(status);
    expect(button("Sign in")!.disabled).toBe(true);
    expect(steps()[0].textContent).toContain(words);
  });

  it("says another copy is running when the error detail names a used address, without showing it", async () => {
    const detail = "listen tcp 127.0.0.1:47811: bind: address already in use";
    await open({ available: true, state: "error", canSignIn: false, detail });
    const text = steps()[0].textContent ?? "";
    expect(text).toContain("Another copy of Antcloud or its helper is running on this Mac");
    expect(text).toContain("Quit it or restart your Mac");
    expect(text).not.toContain("address already in use");
    expect(text).not.toContain("Check the internet on this Mac");
    expect(text).not.toContain(detail);
  });

  it("keeps the internet hint for another error detail, and never shows the detail", async () => {
    const detail = "the connection timed out while signing in";
    await open({ available: true, state: "error", canSignIn: false, detail });
    const text = steps()[0].textContent ?? "";
    expect(text).toContain("Check the internet on this Mac");
    expect(text).not.toContain(detail);
    expect(text).not.toContain("Another copy of Antcloud");
  });

  it("requires an available link for the first step", async () => {
    await open({ available: false, state: "waiting", canSignIn: false });
    expect(stepText(steps()[0])).toBe("To do");
    expect(stepText(steps()[1])).toBe("To do");
    expect(stepText(steps()[2])).toBe("To do");
  });

  it("shows the connected state at the top and explains the optional setup", async () => {
    await open({ available: true, state: "connected", canSignIn: false });
    const pane = container!.querySelector(".set-pane")!.textContent ?? "";
    expect(pane).toContain("Set up your PC helper");
    expect(pane).toContain("Streaming works fully without it");
    expect(pane).toContain("Your PC helper is connected");
    expect(pane).toContain("Tailscale asks for a new sign-in after about six months.");
    expect(pane).not.toMatch(/copied text|clipboard/i);
  });

  it("calls link.signIn from the first step", async () => {
    const bridge = await open({ available: true, state: "sign-in", canSignIn: true });
    await act(async () => {
      button("Sign in")!.click();
      await tick(10);
    });
    expect(bridge.invoked("link.signIn")).toHaveLength(1);
  });

  it("disables the install button without a running stream", async () => {
    await open({ available: true, state: "sign-in", canSignIn: true }, { stream: "Idle" });
    const install = button("Type the install line")!;
    expect(install.disabled).toBe(true);
    expect(container!.textContent).toContain("Start your PC first");
    await act(async () => {
      install.click();
      await tick(10);
    });
    expect(mocks.nova.pasteToVm).not.toHaveBeenCalled();
  });

  it("tells the person how to install during a stream and sends the exact line once per click", async () => {
    await open({ available: true, state: "waiting", canSignIn: false });
    const text = container!.textContent ?? "";
    // A Mac has no Windows key.
    expect(text).not.toContain("Windows key");
    expect(text).toContain("Start button");
    expect(text).toContain("powershell");
    expect(text).toContain("The Antcloud helper is running");
    expect(text).toContain("Type the install line");
    expect(text).toContain(HELPER_INSTALL_LINE);
    const install = button("Type the install line")!;
    expect(install.disabled).toBe(false);

    await act(async () => {
      install.click();
      await tick(10);
    });
    expect(mocks.nova.createClipboardPasteCommand).toHaveBeenCalledWith(HELPER_INSTALL_LINE);
    expect(mocks.nova.pasteToVm).toHaveBeenCalledTimes(1);
    expect(mocks.nova.pasteToVm).toHaveBeenCalledWith(HELPER_INSTALL_LINE);
    expect(mocks.nova.pasteToVm.mock.calls[0][0]).toBe(HELPER_INSTALL_LINE);
    expect(HELPER_INSTALL_LINE).not.toMatch(/[\r\n]/);
    // Long and unreadable for most people, so it stays folded.
    expect(container!.querySelector("details:not([open]) code")?.textContent).toBe(HELPER_INSTALL_LINE);

    await act(async () => {
      install.click();
      await tick(10);
    });
    expect(mocks.nova.pasteToVm).toHaveBeenCalledTimes(2);
  });

  it("copies the install line from the page", async () => {
    await open({ available: true, state: "waiting", canSignIn: false });
    await act(async () => {
      button("Copy")!.click();
      await tick(10);
    });
    expect(clipboardWrite).toHaveBeenCalledWith(HELPER_INSTALL_LINE);
    // The shared clipboard needs the helper, so a normal paste on the PC would find nothing.
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Install line copied",
      `Click the PowerShell window on your PC, then press ${shortcut(CLIPBOARD_HOTKEY, true)}.`,
    );
  });

  it("types a line that still works when the button was pressed twice", () => {
    expect(HELPER_INSTALL_LINE.endsWith("};")).toBe(true);
    expect(HELPER_REMOVE_LINE.endsWith(";")).toBe(true);
  });

  it("numbers the small steps, which the base style would hide", () => {
    const css = readFileSync(join(__dirname, "../src/styles/screens/settings-dev.css"), "utf8");
    expect(css.match(/\.set-substeps \{[^}]*\}/)?.[0]).toContain("list-style: decimal");
  });

  it("does not promise a page that never opens on the PC, and tells where the dot hides", async () => {
    await open({ available: true, state: "waiting", canSignIn: false });
    const text = steps()[2].textContent ?? "";
    expect(text).not.toContain("A page opens on your PC");
    expect(text).toContain("small arrow (^) next to the clock");
    expect(text).toContain("half a minute");
  });

  it("still shows a finished setup as done when the PC is off", async () => {
    await open({ available: true, state: "connected", canSignIn: false });
    await cleanup();
    await open({ available: true, state: "waiting", canSignIn: false }, { stream: "Idle" });
    expect(steps().map(stepText)).toEqual(["Done", "Done", "Done"]);
    const line = container!.querySelector(".set-helper-status")!.textContent ?? "";
    expect(line).toContain("Your PC helper is set up");
    expect(line).not.toContain("is connected");
  });

  it("asks only for the sign-in on this Mac when that one ran out", async () => {
    await open({ available: true, state: "connected", canSignIn: false });
    await cleanup();
    await open({ available: true, state: "sign-in", canSignIn: true });
    expect(steps().map(stepText)).toEqual(["To do", "Done", "Done"]);
    expect(container!.querySelector(".set-helper-status")!.textContent).not.toContain("is set up");
  });

  it("types the line that removes the helper, and forgets that it was there", async () => {
    await open({ available: true, state: "connected", canSignIn: false });
    await act(async () => {
      button("Type the remove line")!.click();
      await tick(10);
    });
    expect(mocks.nova.pasteToVm).toHaveBeenCalledExactlyOnceWith(HELPER_REMOVE_LINE);
    await cleanup();
    await open({ available: true, state: "waiting", canSignIn: false });
    expect(steps().map(stepText)).toEqual(["Done", "To do", "To do"]);
  });

  it("cannot remove the helper without a running stream", async () => {
    await open({ available: true, state: "waiting", canSignIn: false }, { stream: "Idle" });
    expect(button("Type the remove line")!.disabled).toBe(true);
  });

  it("shows the waiting hint, then the same-account hint after two minutes of a stream", async () => {
    vi.useFakeTimers();
    const bridge = new FakeBridge();
    bridge.responses.set("link.status", { available: true, state: "waiting", canSignIn: false });
    (window as unknown as { nova?: unknown }).nova = bridge;
    resetState({ snapshot: { ...baseState.snapshot, state: "Streaming" } });
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    await act(async () => {
      root!.render(
        <MemoryRouter initialEntries={["/settings?section=helper"]}>
          <SettingsScreen />
        </MemoryRouter>,
      );
      await vi.advanceTimersByTimeAsync(10);
    });

    expect(container.textContent).toContain("about 30 seconds after the stream starts");
    expect(container.textContent).not.toContain("Check that both sides use the same account");

    await act(async () => {
      await vi.advanceTimersByTimeAsync(2 * 60 * 1000 - 1);
    });
    expect(container.textContent).not.toContain("Check that both sides use the same account");

    await act(async () => {
      await vi.advanceTimersByTimeAsync(1);
    });
    expect(container.textContent).toContain("Check that both sides use the same account");
    expect(container.textContent).toContain("The list of the round dot shows the one on your PC when the helper is up to date");
    expect(container.textContent).toContain("If no account is shown there, do step 2 again to update the helper");
  });

  it("takes back a remembered setup when the PC does not answer during a long stream", async () => {
    vi.useFakeTimers();
    localStorage.setItem("nova.helper.connected", "1");
    const bridge = new FakeBridge();
    bridge.responses.set("link.status", { available: true, state: "waiting", canSignIn: false });
    (window as unknown as { nova?: unknown }).nova = bridge;
    resetState();
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    await act(async () => {
      root!.render(
        <MemoryRouter initialEntries={["/settings?section=helper"]}>
          <SettingsScreen />
        </MemoryRouter>,
      );
      await vi.advanceTimersByTimeAsync(10);
    });
    expect(steps().map(stepText)).toEqual(["Done", "Done", "Done"]);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(2 * 60 * 1000);
    });
    expect(steps().map(stepText)).toEqual(["Done", "To do", "To do"]);
  });

  it("shows nothing of the helper on Windows", async () => {
    setPlatform("win");
    await open({ available: true, state: "sign-in", canSignIn: true });
    const rail = [...container!.querySelectorAll(".set-rail button")].map((b) => b.textContent?.trim());
    expect(rail).not.toContain("PC helper");
    const text = container!.textContent ?? "";
    expect(text).not.toContain("Set up your PC helper");
    expect(text).not.toContain("Type the install line");
    expect(container!.querySelector("ol.set-steps")).toBeNull();
  });

  it("opens the helper pane from the Clipboard setup hint", async () => {
    await open(
      { available: true, state: "sign-in", canSignIn: true },
      { path: "/settings?section=clipboard" },
    );
    const link = [...container!.querySelectorAll<HTMLAnchorElement>("a")].find(
      (candidate) => candidate.textContent?.trim() === "Set up your PC helper",
    );
    expect(link).toBeTruthy();
    await act(async () => {
      link!.click();
      await tick();
    });
    expect(container!.querySelector("ol.set-steps")).toBeTruthy();
    expect(container!.textContent).toContain("Sign in on this Mac");
  });

  it("opens the helper pane from the Games setup hint", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set("link.status", { available: true, state: "sign-in", canSignIn: true });
    bridge.responses.set("games.list", { helper: "unknown", games: [], pending: null });
    (window as unknown as { nova?: unknown }).nova = bridge;
    resetState({ snapshot: { ...baseState.snapshot, state: "Idle" } });
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    await act(async () => {
      root!.render(
        <MemoryRouter initialEntries={["/games"]}>
          <Routes>
            <Route path="/games" element={<GamesScreen />} />
            <Route path="/settings" element={<SettingsScreen />} />
          </Routes>
        </MemoryRouter>,
      );
      await tick();
    });
    const link = [...container.querySelectorAll<HTMLAnchorElement>("a")].find(
      (candidate) => candidate.textContent?.trim() === "PC helper",
    );
    expect(link).toBeTruthy();
    await act(async () => {
      link!.click();
      await tick();
    });
    expect(container.querySelector("ol.set-steps")).toBeTruthy();
    expect(container.textContent).toContain("Sign in on this Mac");
  });
});
