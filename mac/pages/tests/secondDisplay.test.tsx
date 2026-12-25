import { afterEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { SecondDisplayPilot } from "@/components/nova/SecondDisplayPilot";
import { BridgeMethods } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

let root: Root;
let box: HTMLDivElement;

async function show(bridge: FakeBridge) {
  (window as unknown as { nova?: unknown }).nova = bridge;
  box = document.body.appendChild(document.createElement("div"));
  root = createRoot(box);
  await act(async () => root.render(<SecondDisplayPilot />));
}
const click = () => act(async () => box.querySelector("button")!.click());

afterEach(() => {
  act(() => root.unmount());
  box.remove();
  delete (window as unknown as { nova?: unknown }).nova;
});

describe("second display", () => {
  it("says in words why it did not open", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.secondDisplayStatus, { running: false });
    bridge.failures.set(BridgeMethods.secondDisplayStart, new Error("unknown"));
    await show(bridge);
    await click();
    expect(box.textContent).toBe("Add second displayTry again.");
  });

  it("still offers to remove a display that could not be removed", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.secondDisplayStatus, { running: true });
    bridge.failures.set(BridgeMethods.secondDisplayStop, new Error("offline"));
    await show(bridge);
    await click();
    expect(box.querySelector("button")!.textContent).toBe("Remove second display");
    expect(box.textContent).toMatch(/Wi-Fi/);
  });
});
