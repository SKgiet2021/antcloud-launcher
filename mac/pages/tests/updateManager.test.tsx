import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation, useNavigate } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  pushToast: vi.fn(),
  dismissToast: vi.fn(),
  nova: {
    setFlag: vi.fn(),
    setSettings: vi.fn(),
    openUpdate: vi.fn(),
    runUpdate: vi.fn(),
    checkUpdate: vi.fn(),
    downloadUpdate: vi.fn(),
    closeApp: vi.fn(),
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

import { StartupUpdateNotice } from "@/components/nova/UpdateNotice";
import { Chrome } from "@/components/nova/Chrome";
import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 40) => new Promise((resolve) => setTimeout(resolve, ms));

function LocationProbe() {
  const loc = useLocation();
  return <span data-testid="probe">{`${loc.pathname}:${String((loc.state as { section?: string } | null)?.section ?? "")}`}</span>;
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
    await tick();
  });
  return container;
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

async function clickAria(label: string) {
  const button = document.querySelector(`button[aria-label="${label}"]`) as HTMLButtonElement | null;
  expect(button, `button aria-label "${label}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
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
  mocks.state = {
    ...baseState,
    demo: false,
    flags: { ...baseState.flags, maintenance: "none", updateAvailable: false },
    client: {
      ...baseState.client,
      version: "1.4.2",
      latestVersion: "2.0.0",
      updating: false,
      updateProgress: null,
    },
    settings: { ...baseState.settings },
    snapshot: { ...baseState.snapshot },
  };
  mocks.nova.checkUpdate.mockResolvedValue({ available: true, latestVersion: "0.18.0", downloadUrl: null });
});

afterEach(async () => {
  await cleanupRender();
});

describe("startup update notice", () => {
  it("runs the real check but stays nonblocking, informational, and dismissible per version", async () => {
    await render(
      <MemoryRouter initialEntries={["/"]}>
        <StartupUpdateNotice />
        <LocationProbe />
      </MemoryRouter>,
    );

    expect(mocks.nova.checkUpdate).toHaveBeenCalledTimes(1);
    expect(document.querySelector(".scrim, [role='alertdialog']")).toBeNull();
    expect(document.querySelector(".update-notice")).toBeTruthy();
    let text = document.body.textContent ?? "";
    expect(text).toContain("0.18.0");
    expect(text).toContain("revision R3, built on 0.17.6");
    expect(text).toContain("not been tested together");
    expect(text).not.toContain("keeps working");
    expect(mocks.nova.downloadUpdate).not.toHaveBeenCalled();
    expect(mocks.nova.runUpdate).not.toHaveBeenCalled();
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();

    await clickButton("Details");
    expect(document.querySelector('[data-testid="probe"]')?.textContent).toBe("/settings:updates");
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();

    await clickAria("Dismiss");
    expect(document.querySelector(".update-notice")).toBeNull();
    expect(localStorage.getItem("nova.update.dismissed")).toContain("0.18.0");

    await cleanupRender();
    await render(
      <MemoryRouter>
        <StartupUpdateNotice />
      </MemoryRouter>,
    );
    expect(document.querySelector(".update-notice")).toBeNull();

    await cleanupRender();
    mocks.nova.checkUpdate.mockResolvedValue({ available: true, latestVersion: "0.19.0", downloadUrl: null });
    await render(
      <MemoryRouter>
        <StartupUpdateNotice />
      </MemoryRouter>,
    );
    expect(document.querySelector(".update-notice")?.textContent).toContain("0.19.0");
  });

  it("stays quiet at startup when the check fails; Settings reports the failure", async () => {
    mocks.nova.checkUpdate.mockResolvedValueOnce({ available: false, error: "offline", latestVersion: null, downloadUrl: null });
    await render(
      <MemoryRouter>
        <StartupUpdateNotice />
      </MemoryRouter>,
    );
    expect(document.querySelector(".update-notice")).toBeNull();

    await cleanupRender();
    mocks.nova.checkUpdate.mockResolvedValueOnce(null);
    await render(
      <MemoryRouter>
        <StartupUpdateNotice />
      </MemoryRouter>,
    );
    expect(document.querySelector(".update-notice")).toBeNull();

    await cleanupRender();
    mocks.nova.checkUpdate.mockRejectedValueOnce(new Error("offline"));
    await render(
      <MemoryRouter>
        <StartupUpdateNotice />
      </MemoryRouter>,
    );
    expect(document.querySelector(".update-notice")).toBeNull();

    await cleanupRender();
    mocks.nova.checkUpdate.mockResolvedValueOnce({ available: false, latestVersion: null, downloadUrl: null });
    await render(
      <MemoryRouter>
        <StartupUpdateNotice />
      </MemoryRouter>,
    );
    expect(document.querySelector(".update-notice")).toBeNull();
  });
});

describe("update manager settings and Chrome", () => {
  it("opens Settings updates from Chrome without a direct external open from that action", async () => {
    mocks.state.flags.updateAvailable = true;
    await render(
      <MemoryRouter initialEntries={["/"]}>
        <Chrome />
        <LocationProbe />
      </MemoryRouter>,
    );
    await clickButton("Details");
    expect(document.querySelector('[data-testid="probe"]')?.textContent).toBe("/settings:updates");
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();
  });

  it("separates custom revision, vendor baseline, and latest official with clear check states", async () => {
    await render(
      <MemoryRouter initialEntries={[{ pathname: "/settings", state: { section: "updates" } }]}>
        <SettingsScreen />
      </MemoryRouter>,
    );
    let text = document.body.textContent ?? "";
    expect(text).toContain("Revision R3");
    expect(text).toContain("Built on Antcloud 0.17.6");
    expect(text).toContain("0.17.6");
    expect(text).toContain("Newest from Antcloud");
    expect(text).toContain("Not checked");
    expect(text).toContain("Nothing is installed automatically.");

    mocks.nova.checkUpdate.mockResolvedValueOnce(null);
    await clickButton("Check now");
    text = document.body.textContent ?? "";
    expect(text).toContain("Couldn't check for updates");
    expect(mocks.toast.warn).toHaveBeenCalledWith(
      "Couldn't check for updates",
      "Try again later.",
    );

    mocks.nova.checkUpdate.mockResolvedValueOnce({ available: false, error: "offline", latestVersion: null, downloadUrl: null });
    await clickButton("Check now");
    text = document.body.textContent ?? "";
    expect(text).toContain("Couldn't check for updates");
    expect(text).not.toContain("No update available");
    expect(mocks.toast.warn).toHaveBeenLastCalledWith(
      "Couldn't check for updates",
      "Try again later.",
    );

    mocks.nova.checkUpdate.mockResolvedValueOnce({ available: true, latestVersion: "0.20.0", downloadUrl: null });
    await clickButton("Check now");
    text = document.body.textContent ?? "";
    expect(text).toContain("Update available");
    expect(text).toContain("0.20.0");
    expect(text).not.toContain("Couldn't check for updates");
    expect(mocks.nova.downloadUpdate).not.toHaveBeenCalled();
    expect(mocks.nova.runUpdate).not.toHaveBeenCalled();
    await clickButton("Download installer");
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();
    text = document.body.textContent ?? "";
    expect(text).toContain("Download Antcloud's own installer?");
    expect(text).toContain("overwrite this version");
    await clickButton("Download it");
    expect(mocks.nova.openUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.downloadUpdate).not.toHaveBeenCalled();

    mocks.nova.checkUpdate.mockResolvedValueOnce({ available: false, latestVersion: null, downloadUrl: null });
    await clickButton("Check now");
    text = document.body.textContent ?? "";
    expect(text).toContain("No update available");
    expect(text).not.toContain("Open update page");
    expect(text).not.toContain("Couldn't check for updates");
  });
  it("reapplies a requested section on navigation while keeping rail selection in place", async () => {
    function NavigateToUpdates() {
      const navigate = useNavigate();
      return (
        <button type="button" onClick={() => navigate("/settings", { state: { section: "updates" } })}>
          Jump to updates
        </button>
      );
    }

    await render(
      <MemoryRouter initialEntries={["/settings"]}>
        <SettingsScreen />
        <NavigateToUpdates />
      </MemoryRouter>,
    );
    await clickButton("Alerts and motion");
    expect(document.body.textContent).toContain("Turns off the moving parts");
    await clickButton("Updates");
    expect(document.body.textContent).toContain("Newest from Antcloud");
    await clickButton("Alerts and motion");
    expect(document.body.textContent).toContain("Turns off the moving parts");
    await clickButton("Jump to updates");
    expect(document.body.textContent).toContain("Newest from Antcloud");
  });

});
