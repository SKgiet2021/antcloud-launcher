import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  requestStop: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state };
});
vi.mock("@/lib/nova/sessionActions", async (original) => ({
  ...(await original<typeof import("@/lib/nova/sessionActions")>()),
  requestStop: mocks.requestStop,
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { DashboardScreen } from "@/components/nova/screens/DashboardScreen";
import { GameShelf } from "@/components/nova/GameShelf";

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
    hydrated: true,
    snapshot: { ...baseState.snapshot, state: "Idle" },
    recent: [],
    archive: [],
    segments: [],
    projection: { kind: "none" },
    now: new Date("2026-12-22T12:00:00Z"),
  };
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  document.body.innerHTML = "";
  delete (window as unknown as { nova?: unknown }).nova;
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

describe("Home copy for history and the night plan", () => {
  it("says earlier sessions without inventing a count", async () => {
    mocks.state = {
      ...mocks.state,
      earlier: { count: 1, minutes: 100 },
      segments: [{ id: "earlier", from: 100, to: 200, held: 0, kind: "earlier" }],
    };
    await render(
      <MemoryRouter>
        <DashboardScreen />
      </MemoryRouter>,
    );
    const text = container!.textContent ?? "";
    expect(text).toContain("earlier sessions");
    expect(text).not.toContain("1 earlier session");
  });

  it("explains the night-plan window on the game shelf while the PC is off", async () => {
    const bridge = new FakeBridge();
    (window as unknown as { nova?: unknown }).nova = bridge;
    bridge.responses.set("games.list", {
      helper: "ready",
      games: [{ id: "steam:1", name: "Game 1", source: "steam", shown: true }],
      pending: null,
    });
    mocks.state = {
      ...mocks.state,
      flags: { ...mocks.state.flags, nightPlan: true },
      night: { isOpen: false, nextOpen: "today at 00:30" },
    };
    await render(
      <MemoryRouter>
        <GameShelf />
      </MemoryRouter>,
    );
    const text = container!.textContent ?? "";
    expect(text).toContain("Night plans can start a game from 00:30.");
    expect(text).not.toContain("once your PC is off");
  });
});
