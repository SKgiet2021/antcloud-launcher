import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { act } from "react";
import type { ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { FileTray } from "@/components/nova/FileTray";
import { FakeBridge } from "./fakeBridge";

let bridge: FakeBridge;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

beforeEach(() => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  delete (window as unknown as { nova?: FakeBridge }).nova;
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

describe("FileTray", () => {
  it("shows progress for each file and cancels one by id", async () => {
    const items = [
      { id: "f-1", name: "photo.jpg", totalBytes: 1000, sentBytes: 400, state: "sending" },
      { id: "f-2", name: "clip.mp4", totalBytes: 2000, sentBytes: 0, state: "queued" },
    ];
    bridge.responses.set("files.list", { helper: "ready", items });
    bridge.responses.set("files.cancel", {
      helper: "ready",
      items: [
        { ...items[0], state: "cancelled", error: "cancelled" },
        items[1],
      ],
    });
    const target = await mount();

    expect(target.textContent).toContain("Files to your PC");
    expect(target.textContent).toContain("photo.jpg");
    expect(target.textContent).toContain("clip.mp4");
    expect(target.textContent).toContain("Waiting");
    const bar = target.querySelector('[role="progressbar"]');
    expect(bar?.getAttribute("aria-label")).toBe("Sending photo.jpg");
    expect(bar?.getAttribute("aria-valuenow")).toBe("40");
    expect(target.textContent).toContain("40%");

    const cancel = target.querySelector('button[aria-label="Cancel sending photo.jpg"]') as HTMLButtonElement;
    expect(cancel).toBeTruthy();
    expect(target.querySelector('button[aria-label="Cancel sending clip.mp4"]')).toBeTruthy();
    await act(async () => cancel.click());
    await settle();
    expect(bridge.invoked("files.cancel")).toHaveLength(1);
    expect(bridge.lastPayload("files.cancel")).toEqual({ id: "f-1" });
    expect(target.textContent).toContain("Cancelled.");
  });

  it("shows each failure plainly and the saved name when it changed", async () => {
    bridge.responses.set("files.list", {
      helper: "old",
      items: [
        { id: "f-1", name: "note.txt", totalBytes: 5, sentBytes: 5, state: "done", savedName: "note (2).txt" },
        { id: "f-2", name: "Pictures", totalBytes: 0, sentBytes: 0, state: "failed", error: "folder" },
        { id: "f-3", name: "big.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "noRoom" },
        { id: "f-4", name: "lost.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "notFound" },
        { id: "f-5", name: "lock.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "unreadable" },
        { id: "f-6", name: "drop.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "notConnected" },
        { id: "f-7", name: "gone.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "pcOff" },
        { id: "f-8", name: "cut.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "connection" },
        { id: "f-9", name: "bad?.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "badName" },
        { id: "f-10", name: "x.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "helperOld" },
        { id: "f-11", name: "y.bin", totalBytes: 5, sentBytes: 0, state: "failed", error: "failed" },
        { id: "f-12", name: "moved.bin", totalBytes: 5, sentBytes: 5, state: "failed", error: "changedSaved" },
      ],
    });
    const target = await mount();
    for (const text of [
      "Saved as note (2).txt in Downloads\\From Mac",
      "Folders can't be sent. Zip it first.",
      "There isn't enough room on your PC.",
      "The file was not found.",
      "The file cannot be read.",
      "Your PC is not connected yet.",
      "Your PC is off. Start it and its stream first.",
      "The connection stopped. The file was not sent.",
      "The name cannot be used on a PC. Rename it and try again.",
      "The helper on your cloud PC needs an update before it can take files.",
      "The file was not sent. Try again.",
      "It changed while it was being sent. The copy on your PC may be incomplete. Send it again.",
      "PC helper settings",
    ]) {
      expect(target.textContent).toContain(text);
    }
    expect(target.querySelector('button[aria-label^="Cancel sending"]')).toBeNull();
  });

  it("shows only a final message for a file with the original name", async () => {
    bridge.responses.set("files.list", {
      helper: "ready",
      items: [{ id: "f-1", name: "a.txt", totalBytes: 1, sentBytes: 1, state: "done", savedName: "a.txt" }],
    });
    const target = await mount();
    expect(target.textContent).toContain("Sent to Downloads\\From Mac");
    expect(target.textContent).not.toContain("Saved as");
  });

  it("stays out of the way when nothing was sent", async () => {
    bridge.responses.set("files.list", { helper: "ready", items: [] });
    const target = await mount();
    expect(target.textContent).toBe("");
  });
});
