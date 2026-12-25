import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation } from "react-router-dom";
import type { Game, GamesStatus } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({ state: { value: "Idle" as string }, night: { closed: false }, error: vi.fn() }));

vi.mock("@/lib/nova/useNova", async (load) => {
  const real = await load<typeof import("@/lib/nova/useNova")>();
  return {
    ...real,
    toast: { ...real.toast, error: mocks.error },
    useNova: () => {
      const n = real.useNova();
      return {
        ...n,
        snapshot: { ...n.snapshot, state: mocks.state.value },
        flags: { ...n.flags, nightPlan: mocks.night.closed },
        night: { ...n.night, isOpen: !mocks.night.closed },
      };
    },
  };
});

const { GameShelf, PendingGame } = await import("@/components/nova/GameShelf");
const { GamesScreen } = await import("@/components/nova/screens/GamesScreen");

const game = (id: number, over: Partial<Game> = {}): Game => ({
  id: `steam:${id}`, name: `Game ${id}`, source: "steam", art: null, shape: null, lastPlayed: 100 - id, shown: true, ...over,
});
const list = (games: Game[], over: Partial<GamesStatus> = {}): GamesStatus => ({ helper: "ready", games, pending: null, ...over });

let root: Root | null = null;
let container: HTMLDivElement;
let bridge: FakeBridge;
let path = "";

function Path() {
  path = useLocation().pathname;
  return null;
}

beforeEach(() => {
  mocks.state.value = "Idle";
  mocks.night.closed = false;
  mocks.error.mockClear();
  bridge = new FakeBridge();
  (window as unknown as { nova?: unknown }).nova = bridge;
  container = document.createElement("div");
  document.body.appendChild(container);
});
afterEach(() => {
  act(() => root?.unmount());
  container.remove();
  root = null;
  delete (window as unknown as { nova?: unknown }).nova;
});

async function open(status: unknown, page = <GameShelf />) {
  bridge.responses.set("games.list", status);
  root = createRoot(container);
  await act(async () => {
    root!.render(<MemoryRouter initialEntries={["/"]}>{page}<Path /></MemoryRouter>);
    await new Promise((r) => setTimeout(r, 30));
  });
}
const tiles = () => [...container.querySelectorAll<HTMLButtonElement>(".game-tile")];
const click = (el: Element | undefined) => act(async () => (el as HTMLElement).click());

describe("games on Home", () => {
  it("shows the six last played games that are switched on, never more", async () => {
    await open(list([game(1), game(2, { shown: false }), ...[3, 4, 5, 6, 7, 8].map((i) => game(i))]));
    expect(tiles().map((t) => t.getAttribute("aria-label"))).toEqual([1, 3, 4, 5, 6, 7].map((i) => `Play Game ${i}`));
  });

  it("starts the PC with one click and goes to the start page", async () => {
    await open(list([game(1)]));
    bridge.responses.set("games.play", list([game(1)], { pending: { id: "steam:1", name: "Game 1" } }));
    await click(tiles()[0]);
    expect(bridge.lastPayload("games.play")).toEqual({ id: "steam:1" });
    expect(path).toBe("/launch");
  });

  it("stays put in a running stream, because the app shows the stream itself", async () => {
    mocks.state.value = "Streaming";
    await open(list([game(1)]));
    bridge.responses.set("games.play", list([game(1)]));
    await click(tiles()[0]);
    expect(bridge.invoked("games.play")).toHaveLength(1);
    expect(path).toBe("/");
  });

  it("says why when the app refuses, and does not leave the page", async () => {
    await open(list([game(1)]));
    bridge.failures.set("games.play", new Error("This game is not on your cloud PC any more."));
    await click(tiles()[0]);
    expect(mocks.error).toHaveBeenCalledWith("That did not work", "This game is not on your cloud PC any more.");
    expect(path).toBe("/");
  });

  it.each(["Cooldown", "night"])("does nothing while starting is impossible (%s)", async (why) => {
    if (why === "night") mocks.night.closed = true;
    else mocks.state.value = why;
    await open(list([game(1)]));
    await click(tiles()[0]);
    expect(bridge.invoked("games.play")).toHaveLength(0);
    expect(container.textContent).not.toContain("One click");
  });

  it("explains an empty shelf", async () => {
    await open(list([], { helper: "unknown" }));
    expect(container.textContent).toContain("half a minute into your next stream");
    await act(async () => bridge.emit("games.changed", list([], { helper: "old" })));
    expect(container.textContent).toContain("needs an update");
    await act(async () => bridge.emit("games.changed", list([game(1, { source: "shortcut", shown: false })])));
    expect(container.textContent).toContain("Choose what to show here");
  });

  it("is not there at all in a build without games", async () => {
    await open({ ok: true });
    expect(container.querySelector(".shelf")).toBeNull();
  });

  it("asks for a picture once and writes the name only without a cover", async () => {
    bridge.responses.set("games.art", { data: "data:image/jpeg;base64,AAAA" });
    await open(list([game(1, { art: "tagA", shape: "tall" }), game(2, { art: "tagB", shape: "icon" }), game(3)]));
    expect(bridge.invoked("games.art").map((i) => i.payload)).toEqual([{ id: "steam:1" }, { id: "steam:2" }]);
    expect(tiles().map((t) => [Boolean(t.querySelector("img")), t.textContent])).toEqual([
      [true, ""], [true, "Game 2"], [false, "Game 3"],
    ]);
    await act(async () => bridge.emit("games.changed", list([game(1, { art: "tagA", shape: "tall", lastPlayed: 999 })])));
    expect(bridge.invoked("games.art")).toHaveLength(2);
  });
});

describe("while the PC starts", () => {
  it("names the game that comes up and lets you drop it", async () => {
    await open(list([game(1)], { pending: { id: "steam:1", name: "Game 1" } }), <PendingGame />);
    expect(container.textContent).toContain("Game 1 opens by itself");
    bridge.responses.set("games.cancel", list([game(1)]));
    await click(container.querySelector("button")!);
    expect(bridge.invoked("games.cancel")).toHaveLength(1);
    expect(container.textContent).toBe("");
  });
});

describe("all games", () => {
  it("lists games and shortcuts apart and switches what Home shows", async () => {
    await open(list([game(1), game(2, { source: "shortcut", name: "Block Builder", shown: false })]), <GamesScreen />);
    expect([...container.querySelectorAll(".games-group-title")].map((h) => h.textContent)).toEqual(["Installed games", "Desktop shortcuts"]);
    const toggle = container.querySelector('[aria-label="Show Block Builder on Home"]')!;
    expect(toggle.getAttribute("aria-checked")).toBe("false");
    await click(toggle);
    expect(bridge.lastPayload("games.show")).toEqual({ id: "steam:2", shown: true });
  });
});
