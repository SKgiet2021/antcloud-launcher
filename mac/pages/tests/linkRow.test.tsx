import { afterEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { FakeBridge } from "./fakeBridge";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

afterEach(() => {
  act(() => root?.unmount());
  container?.remove();
  root = container = null;
  delete (window as unknown as { nova?: unknown }).nova;
});

/** Opens Settings > Clipboard with a host that answers link.status like this. */
async function open(status: unknown) {
  const bridge = new FakeBridge();
  bridge.responses.set("link.status", status);
  (window as unknown as { nova?: unknown }).nova = bridge;
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter initialEntries={["/settings?section=clipboard"]}>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await new Promise((r) => setTimeout(r, 50));
  });
  const row = [...container.querySelectorAll(".set-row")].find((r) => r.textContent?.includes("Link to your cloud PC"));
  return { bridge, row };
}

describe("built-in link in Settings", () => {
  it.each([
    ["connected", "Connected"],
    ["waiting", "Waiting for your cloud PC"],
    ["off", "Off"],
    ["something-new", "Starting"],
  ])("shows %s as %s", async (state, label) => {
    const { row } = await open({ available: true, state, canSignIn: false });
    expect(row?.querySelector(".set-val")?.textContent).toBe(label);
    expect(row?.querySelector("button")).toBeNull();
  });

  it("offers sign-in only when it is needed", async () => {
    const { bridge, row } = await open({ available: true, state: "sign-in", canSignIn: true });
    await act(async () => row?.querySelector("button")?.click());
    expect(bridge.invoked("link.signIn")).toHaveLength(1);
  });

  it("shows nothing in a build without the link", async () => {
    expect((await open({ available: false, state: "off", canSignIn: false })).row).toBeUndefined();
    expect((await open(null)).row).toBeUndefined();
  });
});
