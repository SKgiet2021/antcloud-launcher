import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import type { ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { FileTray } from "@/components/nova/FileTray";
import {
  FILES_FROM_PC_LINE,
  FILES_FROM_PC_TITLE,
  HELPER_OLD_FROM_PC,
  SKIPPED_FOLDERS,
  fileReceiveErrorText,
  fileTrayTitle,
} from "@/components/nova/filesCopy";
import { defaultSettings } from "@/lib/nova/assemble";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import type { FromPcStatus } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: { setSettings: vi.fn(async (_patch: unknown) => true) },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";

let bridge: FakeBridge;
let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
const originalPlatform = Object.getOwnPropertyDescriptor(navigator, "platform");
const originalUserAgent = Object.getOwnPropertyDescriptor(navigator, "userAgent");

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.nova.setSettings.mockReset();
  mocks.nova.setSettings.mockResolvedValue(true);
  mocks.state = {
    ...baseState,
    demo: false,
    hydrated: true,
    snapshot: { ...baseState.snapshot, state: "Streaming" },
    settings: { ...defaultSettings(), filesFromPc: true },
  };
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  delete (window as unknown as { nova?: FakeBridge }).nova;
  if (originalPlatform) Object.defineProperty(navigator, "platform", originalPlatform);
  else Reflect.deleteProperty(navigator, "platform");
  if (originalUserAgent) Object.defineProperty(navigator, "userAgent", originalUserAgent);
  else Reflect.deleteProperty(navigator, "userAgent");
});

async function settle(): Promise<void> {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

async function mount(node: ReactNode = <FileTray />): Promise<HTMLDivElement> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(<MemoryRouter>{node}</MemoryRouter>);
  });
  await settle();
  return container;
}

function status(over: Partial<FromPcStatus> = {}): FromPcStatus {
  return { helper: "ok", folder: "To Mac", skipped: 0, items: [], ...over };
}

describe("filesCopy for files from the PC", () => {
  it("picks the heading for the directions on show", () => {
    expect(fileTrayTitle(true, false)).toBe("Files to your PC");
    expect(fileTrayTitle(false, true)).toBe("Files from your PC");
    expect(fileTrayTitle(true, true)).toBe("Files");
  });

  it("gives one plain sentence for each reason a file did not arrive", () => {
    expect(fileReceiveErrorText("connection")).toBe("The connection stopped. The file did not arrive.");
    expect(fileReceiveErrorText("noRoom")).toBe("There isn't enough room on your Mac.");
    expect(fileReceiveErrorText("changed")).toBe("The file changed on your PC while it was coming.");
    expect(fileReceiveErrorText("gone")).toBe("The file is no longer on your PC.");
    expect(fileReceiveErrorText("unwritable")).toBe("Antcloud can't save to Downloads > From PC.");
    expect(fileReceiveErrorText("other")).toBe("The file did not arrive. Try again.");
  });

  it("sends files from the PC by default", () => {
    expect(defaultSettings().filesFromPc).toBe(true);
  });
});

describe("FileTray with files from the PC", () => {
  it("names the new copy when another file already had its name", async () => {
    bridge.responses.set("files.list", { helper: "ready", items: [] });
    bridge.responses.set("fromPc.list", status({ items: [
      { id: "new", name: "report.pdf", totalBytes: 10, receivedBytes: 10,
        state: "done", savedName: "report (2).pdf", error: null },
    ] }));
    bridge.responses.set("fromPc.show", null);
    const target = await mount();
    expect(target.querySelector(".files-name")?.textContent).toBe("report (2).pdf");
    const show = target.querySelector<HTMLButtonElement>('button[aria-label="Show report (2).pdf in Finder"]');
    expect(show).toBeTruthy();
    await act(async () => show!.click());
    expect(bridge.lastPayload("fromPc.show")).toEqual({ id: "new" });
  });

  it("shows only the receiving title when nothing is being sent", async () => {
    const items = [
      { id: "r-1", name: "report.pdf", totalBytes: 1000, receivedBytes: 250, state: "receiving" as const, savedName: null, error: null },
      { id: "r-2", name: "photo.jpg", totalBytes: 0, receivedBytes: 0, state: "queued" as const, savedName: null, error: null },
      { id: "r-3", name: "done.txt", totalBytes: 10, receivedBytes: 10, state: "done" as const, savedName: "done.txt", error: null },
      { id: "r-4", name: "gone.txt", totalBytes: 10, receivedBytes: 0, state: "failed" as const, savedName: null, error: "gone" as const },
      { id: "r-5", name: "old.txt", totalBytes: 10, receivedBytes: 1, state: "cancelled" as const, savedName: null, error: null },
    ];
    bridge.responses.set("files.list", { helper: "ready", items: [] });
    bridge.responses.set("fromPc.list", status({ items }));
    bridge.responses.set(
      "fromPc.cancel",
      status({ items: items.map((item) => (item.id === "r-1" ? { ...item, state: "cancelled" as const } : item)) }),
    );
    bridge.responses.set("fromPc.show", { ok: true });
    bridge.responses.set("fromPc.retry", status({ items }));
    const target = await mount();

    expect(target.querySelector("h2")?.textContent).toBe("Files from your PC");
    expect(target.textContent).toContain("report.pdf");
    expect(target.textContent).toContain("25%");
    expect(target.textContent).toContain("Waiting");
    expect(target.textContent).toContain("On your Mac");
    expect(target.textContent).toContain("The file is no longer on your PC.");
    expect(target.textContent).toContain("Cancelled.");
    const bar = target.querySelector('[role="progressbar"]');
    expect(bar?.getAttribute("aria-label")).toBe("Receiving report.pdf");
    expect(bar?.getAttribute("aria-valuenow")).toBe("25");
    const arrows = [...target.querySelectorAll(".files-arrow")].map((a) => a.textContent);
    expect(arrows.every((a) => a === "↓")).toBe(true);
    expect(target.querySelectorAll(".files-arrow")).toHaveLength(5);

    bridge.responses.set("fromPc.cancel", status({ items }));

    const cancel = target.querySelector('button[aria-label="Cancel receiving report.pdf"]') as HTMLButtonElement;
    expect(cancel).toBeTruthy();
    expect(target.querySelector('button[aria-label="Cancel receiving photo.jpg"]')).toBeTruthy();
    await act(async () => cancel.click());
    await settle();
    expect(bridge.invoked("fromPc.cancel")).toHaveLength(1);
    expect(bridge.lastPayload("fromPc.cancel")).toEqual({ id: "r-1" });

    const show = target.querySelector('button[aria-label="Show done.txt in Finder"]') as HTMLButtonElement;
    expect(show.textContent?.trim()).toBe("Show in Finder");
    await act(async () => show.click());
    await settle();
    expect(bridge.lastPayload("fromPc.show")).toEqual({ id: "r-3" });

    const retry = target.querySelector('button[aria-label="Try again receiving gone.txt"]') as HTMLButtonElement;
    expect(retry.textContent?.trim()).toBe("Try again");
    await act(async () => retry.click());
    await settle();
    expect(bridge.invoked("fromPc.retry")).toHaveLength(1);
    expect(bridge.lastPayload("fromPc.retry")).toEqual({ id: "r-4" });
  });

  it("puts both directions in one tray with an arrow each", async () => {
    bridge.responses.set("files.list", {
      helper: "ready",
      items: [{ id: "f-1", name: "up.txt", totalBytes: 1, sentBytes: 1, state: "done", savedName: "up.txt" }],
    });
    bridge.responses.set(
      "fromPc.list",
      status({
        items: [
          { id: "r-1", name: "down.txt", totalBytes: 1, receivedBytes: 1, state: "done", savedName: "down.txt", error: null },
        ],
      }),
    );
    const target = await mount();
    expect(target.querySelectorAll(".files-tray")).toHaveLength(1);
    expect(target.querySelector("h2")?.textContent).toBe("Files");
    expect(target.textContent).toContain("up.txt");
    expect(target.textContent).toContain("down.txt");
    const arrows = [...target.querySelectorAll(".files-arrow")].map((a) => a.textContent);
    expect(arrows).toEqual(["↑", "↓"]);
  });

  it("stays away when only the helper is old, that belongs in Settings", async () => {
    bridge.responses.set("files.list", { helper: "ready", items: [] });
    bridge.responses.set("fromPc.list", status({ helper: "old", items: [] }));
    const target = await mount();
    expect(target.textContent).toBe("");
  });
});

describe("Settings > Files from your PC", () => {
  function setMac() {
    Object.defineProperty(navigator, "platform", { configurable: true, value: "MacIntel" });
    Object.defineProperty(navigator, "userAgent", {
      configurable: true,
      value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)",
    });
  }

  async function open(): Promise<HTMLDivElement> {
    setMac();
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    await act(async () => {
      root?.render(
        <MemoryRouter initialEntries={["/settings?section=files"]}>
          <SettingsScreen />
        </MemoryRouter>,
      );
    });
    await settle();
    return container;
  }

  it("explains the folder, holds the switch and opens the folder", async () => {
    bridge.responses.set("fromPc.list", status());
    const target = await open();
    expect(target.textContent).toContain(FILES_FROM_PC_TITLE);
    expect(target.textContent).toContain(FILES_FROM_PC_LINE);
    expect(target.textContent).not.toContain(HELPER_OLD_FROM_PC);
    expect(target.textContent).not.toContain(SKIPPED_FOLDERS);
    const toggle = target.querySelector('button[role="switch"][aria-label="Files from your PC"]') as HTMLButtonElement;
    expect(toggle.getAttribute("aria-checked")).toBe("true");
    await act(async () => toggle.click());
    expect(mocks.nova.setSettings).toHaveBeenCalledWith({ filesFromPc: false });

    const openFolder = [...target.querySelectorAll("button")].find(
      (b) => b.textContent?.trim() === "Open folder",
    ) as HTMLButtonElement;
    expect(openFolder).toBeTruthy();
    await act(async () => openFolder.click());
    await settle();
    expect(bridge.invoked("fromPc.show")).toHaveLength(1);
    expect(bridge.lastPayload("fromPc.show")).toEqual({});
  });

  it("says when the helper is old and when something was skipped", async () => {
    bridge.responses.set("fromPc.list", status({ helper: "old", skipped: 2 }));
    const target = await open();
    expect(target.textContent).toContain(
      "The helper on your cloud PC needs an update before it can send files.",
    );
    expect(target.textContent).toContain("Folders can't be sent. Zip it first.");
  });
});

describe("MockHostBridge from the PC", () => {
  it("offers a small example and follows retry and cancel", async () => {
    const mock = new MockSessionController();
    const host = new MockHostBridge(mock);
    const events: FromPcStatus[] = [];
    const off = host.on("fromPc.changed", (payload) => events.push(payload as FromPcStatus));
    const initial = await host.invoke<FromPcStatus>("fromPc.list");
    expect(initial.helper).toBe("ok");
    expect(initial.folder).toBe("To Mac");
    expect(initial.items.length).toBeGreaterThan(0);
    const id = initial.items[0].id;

    const retried = await host.invoke<FromPcStatus>("fromPc.retry", { id });
    expect(retried.items[0].state).toBe("queued");
    const cancelled = await host.invoke<FromPcStatus>("fromPc.cancel", { id });
    expect(cancelled.items[0].state).toBe("cancelled");
    expect(events.length).toBe(2);
    await expect(host.invoke("fromPc.show", { id })).resolves.toEqual({ ok: true });
    off();
    host.dispose();
    mock.dispose();
  });
});
