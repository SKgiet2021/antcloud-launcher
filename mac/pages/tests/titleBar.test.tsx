import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const h = vi.hoisted(() => ({ state: {} as Record<string, unknown>, askMacApp: vi.fn() }));

vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));
vi.mock("@/lib/nova/useNova", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/nova/useNova")>()),
  useNova: () => h.state,
}));
vi.mock("@/lib/nova/platform", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/nova/platform")>()),
  inMacApp: () => true,
  askMacApp: h.askMacApp,
}));

import { Frame } from "@/components/nova/Frame";
import { TopBar } from "@/components/nova/ui";
import { defaultSettings } from "@/lib/nova/assemble";

let root: Root;

beforeEach(() => {
  vi.stubGlobal("ResizeObserver", class { observe() {} disconnect() {} });
  h.askMacApp.mockClear();
  h.state = {
    demo: false,
    hydrated: true,
    plan: null,
    recording: null,
    snapshot: { state: "Idle" },
    machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
    settings: defaultSettings(),
    flags: {},
  };
  const container = document.createElement("div");
  document.body.append(container);
  root = createRoot(container);
  act(() =>
    root.render(
      <MemoryRouter>
        <Frame label="Home">
          <TopBar />
        </Frame>
      </MemoryRouter>,
    ),
  );
});

afterEach(() => {
  act(() => root.unmount());
  document.body.innerHTML = "";
  vi.unstubAllGlobals();
});

const press = (selector: string, type = "mousedown", detail = 1) =>
  act(() => {
    const target = document.querySelector(selector);
    expect(target, selector).not.toBeNull();
    target!.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, button: 0, detail }));
  });

it("moves the window by the header that fills the title bar, not only by the bar behind it", () => {
  for (const place of [".mac-titlebar .scr-top", ".mac-titlebar .main-nav", ".mac-titlebar"]) {
    h.askMacApp.mockClear();
    press(place);
    expect(h.askMacApp, place).toHaveBeenCalledWith("app.dragWindow");
  }
});

it("zooms on a double click, and leaves the links alone", () => {
  press(".mac-titlebar .scr-top", "dblclick", 2);
  expect(h.askMacApp).toHaveBeenCalledWith("app.titleBarDoubleClick");

  h.askMacApp.mockClear();
  press(".mac-titlebar .main-nav a");
  press(".mac-titlebar .wordmark", "dblclick", 2);
  expect(h.askMacApp).not.toHaveBeenCalled();
});
