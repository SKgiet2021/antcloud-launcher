import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  nova: {
    stop: vi.fn(),
    clearError: vi.fn(),
    connect: vi.fn(),
    setSettings: vi.fn(),
    applyPreset: vi.fn(),
    state: {} as Record<string, any>,
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => mocks.state,
    nova: mocks.nova,
    toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
  };
});

import { ErrorScreen } from "@/components/nova/screens/ErrorScreen";
import { StreamSettingsScreen } from "@/components/nova/screens/StreamSettingsScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  mocks.state = {
    ...baseState,
    demo: false,
    settings: { ...baseState.settings, confirmStop: false },
    snapshot: { ...baseState.snapshot, state: "Error", error: "videonotstarting" },
  };
  mocks.nova.state = mocks.state;
  mocks.nova.stop.mockReset().mockResolvedValue(undefined);
  mocks.nova.clearError.mockReset();
  mocks.nova.connect.mockReset().mockResolvedValue(undefined);
  mocks.nova.setSettings.mockReset().mockResolvedValue(true);
  mocks.nova.applyPreset.mockReset().mockResolvedValue(true);
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  document.body.innerHTML = "";
});

async function render(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(node);
    await tick();
  });
}

describe("when the stream did not open", () => {
  it("offers a Stop PC button on the error page", async () => {
    await render(
      <MemoryRouter initialEntries={["/errors/videonotstarting"]}>
        <Routes>
          <Route path="/errors/:reason" element={<ErrorScreen />} />
        </Routes>
      </MemoryRouter>,
    );
    const stop = [...document.querySelectorAll("button")].find(
      (b) => b.textContent?.trim() === "Stop PC",
    );
    expect(stop, "Stop PC button").toBeTruthy();
    await act(async () => {
      stop!.click();
      await tick();
    });
    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
  });

  it("shows Connect again on the stream settings page", async () => {
    await render(
      <MemoryRouter>
        <StreamSettingsScreen />
      </MemoryRouter>,
    );
    const connect = [...document.querySelectorAll("button")].find(
      (b) => b.textContent?.trim() === "Connect again",
    );
    expect(connect, "Connect again button").toBeTruthy();
    await act(async () => {
      connect!.click();
      await tick();
    });
    expect(mocks.nova.clearError).toHaveBeenCalledTimes(1);
    expect(mocks.nova.connect).toHaveBeenCalledTimes(1);
  });
});
