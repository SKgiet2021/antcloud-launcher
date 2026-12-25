import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  pushToast: vi.fn(),
  dismissToast: vi.fn(),
  nova: {
    connect: vi.fn(),
    setSettings: vi.fn(),
    setFlag: vi.fn(),
    openUpdate: vi.fn(),
    runUpdate: vi.fn(),
    checkUpdate: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => mocks.state,
    useToasts: () => [],
    pushToast: mocks.pushToast,
    dismissToast: mocks.dismissToast,
    nova: mocks.nova,
    toast: mocks.toast,
  };
});

import { GlobalLayer } from "@/components/nova/GlobalLayer";
import { Chrome } from "@/components/nova/Chrome";
import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 40) => new Promise((resolve) => setTimeout(resolve, ms));

type StatePatch = Partial<Omit<NovaState, "flags" | "client">> & {
  flags?: Partial<NovaState["flags"]>;
  client?: Partial<NovaState["client"]>;
};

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
    await tick();
  });
  return container;
}

async function patchState(patch: StatePatch) {
  const { flags, client, ...rest } = patch;
  mocks.state = {
    ...mocks.state,
    ...rest,
    flags: { ...mocks.state.flags, ...flags },
    client: { ...mocks.state.client, ...client },
  };
  await act(async () => {
    root!.render(<Chrome />);
    await tick();
  });
}

async function press(target: EventTarget, init: KeyboardEventInit) {
  await act(async () => {
    target.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ...init }));
    await tick();
  });
}

async function clickButton(label: string) {
  const button = [...document.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );
  expect(button, `button "${label}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
  return button as HTMLButtonElement;
}

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  localStorage.clear();
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.pushToast.mockReset();
  mocks.dismissToast.mockReset();
  mocks.state = {
    ...baseState,
    demo: false,
    maintenanceMessage: null,
    maintenanceStartTime: null,
    settings: { ...baseState.settings },
    client: {
      ...baseState.client,
      version: "1.4.2",
      latestVersion: "2.0.0",
      updating: false,
      updateProgress: null,
    },
    flags: { ...baseState.flags, maintenance: "none", updateAvailable: false },
    snapshot: { ...baseState.snapshot },
  };
  mocks.nova.checkUpdate.mockResolvedValue({ available: true, latestVersion: "2.1.0", downloadUrl: null });
});

afterEach(async () => {
  await cleanupRender();
});

describe("GlobalLayer shortcuts and connectivity", () => {
  it("traps focus in the shortcuts dialog, restores focus, and keeps Esc/F1", async () => {
    await render(
      <MemoryRouter>
        <button type="button" id="opener">
          opener
        </button>
        <GlobalLayer />
      </MemoryRouter>,
    );
    const opener = document.getElementById("opener") as HTMLButtonElement;
    opener.focus();
    expect(document.activeElement).toBe(opener);

    await press(document.body, { key: "F1" });
    const dialog = document.querySelector('[role="dialog"]') as HTMLElement;
    expect(dialog).toBeTruthy();
    expect(dialog.getAttribute("aria-modal")).toBe("true");
    const close = dialog.querySelector('button[aria-label="Close shortcuts"]') as HTMLButtonElement;
    expect(dialog.contains(document.activeElement)).toBe(true);
    expect(document.activeElement).toBe(close);

    opener.focus();
    await press(opener, { key: "Tab" });
    expect(dialog.contains(document.activeElement)).toBe(true);

    await press(close, { key: "Tab", shiftKey: true });
    expect(dialog.contains(document.activeElement)).toBe(true);

    await press(document.body, { key: "Escape" });
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect(document.activeElement).toBe(opener);
  });

  it("does not promise sessions are held, reconnected, or restored automatically", async () => {
    await render(
      <MemoryRouter>
        <GlobalLayer />
      </MemoryRouter>,
    );
    window.dispatchEvent(new Event("online"));
    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await tick();
    });
    const banner = document.querySelector(".banner-offline")?.textContent ?? "";
    expect(banner).not.toContain("Live sessions hold");
    expect(banner).toContain("open stream may drop");
    expect(banner).toContain("connect again");

    await act(async () => {
      window.dispatchEvent(new Event("online"));
      await tick();
    });
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Back online",
      expect.stringContaining("connect again"),
    );
    expect(mocks.toast.ok.mock.calls.at(-1)?.[1]).not.toContain("picks up where it was");
    // The banner says it once. A message beside it would repeat it.
    expect(mocks.toast.warn).not.toHaveBeenCalled();
    expect(document.querySelector(".banner-offline")).toBeNull();
  });
});

describe("Chrome update banner and maintenance labels", () => {
  it("dismisses the host update banner locally per version and keeps demo dismissal", async () => {
    mocks.state.flags.updateAvailable = true;
    await render(<Chrome />);
    expect(document.body.textContent).toContain("Update available");
    await clickButton("×");
    expect(document.body.textContent).not.toContain("Update available");
    expect(mocks.nova.setFlag).not.toHaveBeenCalled();

    await patchState({ client: { latestVersion: "2.0.1" } });
    expect(document.body.textContent).toContain("Update available");
    await clickButton("×");
    expect(document.body.textContent).not.toContain("Update available");

    await cleanupRender();
    await render(<Chrome />);
    expect(document.body.textContent).not.toContain("Update available");

    await cleanupRender();
    mocks.state.demo = true;
    mocks.state.flags.updateAvailable = true;
    mocks.state.client = { ...mocks.state.client, latestVersion: "1.5.0" };
    await render(<Chrome />);
    await clickButton("×");
    expect(mocks.nova.setFlag).toHaveBeenCalledWith({ updateAvailable: false });
  });

  it("labels maintenance notifications as in-app and shows a clear enabled state", async () => {
    mocks.state.flags.maintenance = "partial";
    await render(<Chrome />);
    expect(document.body.textContent).toContain("Tell me when it's over");
    expect(document.body.textContent).not.toContain("We'll notify you");
    await clickButton("Tell me when it's over");
    expect(document.body.textContent).toContain("We'll tell you");
    expect(document.querySelector('button[aria-pressed="true"]')).toBeTruthy();
    await clickButton("We'll tell you");
    expect(document.body.textContent).toContain("Tell me when it's over");
  });
});

describe("Settings updates pane", () => {
  it("offers the installer download for a host-reported update and still lets ordinary checks recheck", async () => {
    mocks.state.flags.updateAvailable = true;
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Updates");
    expect(document.body.textContent).toContain("Newest from Antcloud");
    expect(document.body.textContent).toContain("Download installer");
    expect(document.body.textContent).toContain("Check for updates");

    await clickButton("Download installer");
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();
    expect(document.body.textContent).toContain("Download Antcloud's own installer?");
    expect(document.body.textContent).toContain("overwrite this version");
    await clickButton("Download it");
    expect(mocks.nova.openUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.checkUpdate).not.toHaveBeenCalled();

    await clickButton("Check now");
    expect(mocks.nova.checkUpdate).toHaveBeenCalledTimes(1);
    expect(document.body.textContent).toContain("2.1.0");

    await clickButton("Check now");
    expect(mocks.nova.checkUpdate).toHaveBeenCalledTimes(2);
  });

  it("preserves demo update controls", async () => {
    mocks.state.demo = true;
    mocks.state.flags.updateAvailable = true;
    mocks.state.client = { ...mocks.state.client, version: "1.4.2", latestVersion: "1.5.0" };
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await clickButton("Updates");
    await clickButton("Update to 1.5.0");
    expect(mocks.nova.runUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();
  });
});