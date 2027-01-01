import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation } from "react-router-dom";
import type { Game, GameSettings, GamesStatus } from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({
  state: { value: "Idle" as string },
  night: { closed: false },
  caps: { known: false, maxFps: 144 },
  error: vi.fn(),
}));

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
        capsKnown: mocks.caps.known,
        caps: { ...n.caps, maxFps: mocks.caps.maxFps },
      };
    },
  };
});

const { GameShelf, PendingGame } = await import("@/components/nova/GameShelf");
const { GamesScreen } = await import("@/components/nova/screens/GamesScreen");

const game = (id: number, over: Partial<Game> = {}): Game => ({
  id: `steam:${id}`, name: `Game ${id}`, source: "steam", art: null, shape: null, lastPlayed: 100 - id, shown: true,
  settings: { resolution: null, fps: null, bitrateKbps: null, mouse: null }, ...over,
});
const list = (games: Game[], over: Partial<GamesStatus> = {}): GamesStatus =>
  ({ helper: "ready", games, pending: null, active: null, ...over });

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
  mocks.caps.known = false;
  mocks.caps.maxFps = 144;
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

const wait = () => act(async () => new Promise((r) => setTimeout(r, 10)));
const dialog = () => document.body.querySelector<HTMLElement>('[role="dialog"]');
const radio = (groupName: string, label: string) =>
  [...document.body.querySelectorAll<HTMLButtonElement>(`[role="radiogroup"][aria-label="${groupName}"] [role="radio"]`)]
    .find((button) => button.textContent === label);
const radioLabels = (groupName: string) =>
  [...document.body.querySelectorAll<HTMLButtonElement>(`[role="radiogroup"][aria-label="${groupName}"] [role="radio"]`)]
    .map((button) => button.textContent);
const checked = (groupName: string) =>
  [...document.body.querySelectorAll<HTMLButtonElement>(`[role="radiogroup"][aria-label="${groupName}"] [role="radio"]`)]
    .find((button) => button.getAttribute("aria-checked") === "true")?.textContent;

const setupButton = (container: ParentNode, id: number) =>
  container.querySelector<HTMLButtonElement>(`button.game-setup[data-game-id="steam:${id}"]`)!;

const gameWith = (settings: Partial<GameSettings>, over: Partial<Game> = {}) =>
  game(1, {
    settings: { resolution: null, fps: null, bitrateKbps: null, mouse: null, ...settings },
    ...over,
  });

async function openSetup(status: GamesStatus, page = <GameShelf />, id = 1) {
  await open(status, page);
  const button = setupButton(container, id);
  button.focus();
  await click(button);
  expect(dialog()).not.toBeNull();
}

describe("per-game settings", () => {
  it("offers Set up under a Home tile, opens a named dialog and lists every choice", async () => {
    await openSetup(list([gameWith({}, { name: "Counter-Strike 2" })], { active: null }));

    const button = setupButton(container, 1);
    expect(button.textContent).toBe("Set up");
    expect(container.querySelector(".shelf-item .game-setup")).toBe(button);
    expect(dialog()!.getAttribute("aria-labelledby")).toBe("game-settings-title");
    expect(document.getElementById("game-settings-title")!.textContent).toBe("Set up Counter-Strike 2");
    expect(dialog()!.textContent).toContain("These apply when you play this game. Your usual settings stay as they are.");
    expect(radioLabels("Resolution")).toEqual(["Usual", "360p", "720p", "1080p", "1440p", "4K"]);
    expect(radioLabels("Frame rate")).toEqual(["Usual", "30", "60", "90", "120", "144", "240"]);
    expect(radioLabels("Quality")).toEqual(["Usual", "My own"]);
    expect(radioLabels("Mouse")).toEqual(["Usual", "Locked", "Free"]);
    expect(checked("Resolution")).toBe("Usual");
    expect(checked("Frame rate")).toBe("Usual");
    expect(checked("Quality")).toBe("Usual");
    expect(checked("Mouse")).toBe("Usual");
    expect(document.body.querySelector('input[type="range"]')).toBeNull();
  });

  it("puts Set up on Games for every game, including ones not on Home", async () => {
    await openSetup(list([game(1), game(2, { name: "Hidden game", shown: false })]), <GamesScreen />, 2);
    expect(setupButton(container, 2).closest(".games-item")).not.toBeNull();
    expect(document.getElementById("game-settings-title")!.textContent).toBe("Set up Hidden game");
  });

  it("saves each choice by helper id with the exact four fields", async () => {
    await openSetup(list([game(1, { name: "Game 1", shown: true })]));
    bridge.responses.set("games.setSettings", { games: list([game(1)]), mouseNow: null });

    await click(radio("Resolution", "720p"));
    await wait();
    expect(bridge.lastPayload("games.setSettings")).toEqual({
      id: "steam:1",
      settings: { resolution: "P720", fps: null, bitrateKbps: null, mouse: null },
    });

    await click(radio("Frame rate", "90"));
    await wait();
    expect(bridge.lastPayload("games.setSettings")).toEqual({
      id: "steam:1",
      settings: { resolution: "P720", fps: 90, bitrateKbps: null, mouse: null },
    });

    await click(radio("Quality", "My own"));
    await wait();
    expect(bridge.lastPayload("games.setSettings")).toEqual({
      id: "steam:1",
      settings: { resolution: "P720", fps: 90, bitrateKbps: 20000, mouse: null },
    });
    const slider = document.body.querySelector<HTMLInputElement>('input[type="range"]')!;
    expect(slider.value).toBe("20000");
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(slider, "30500");
      slider.dispatchEvent(new Event("input", { bubbles: true }));
      await new Promise((r) => setTimeout(r, 10));
    });
    expect(bridge.lastPayload("games.setSettings")).toEqual({
      id: "steam:1",
      settings: { resolution: "P720", fps: 90, bitrateKbps: 30500, mouse: null },
    });

    await click(radio("Mouse", "Locked"));
    await wait();
    expect(bridge.lastPayload("games.setSettings")).toEqual({
      id: "steam:1",
      settings: { resolution: "P720", fps: 90, bitrateKbps: 30500, mouse: "locked" },
    });
    expect(bridge.invoked("settings.set")).toHaveLength(0);
  });

  it("keeps two games with the same name apart by id", async () => {
    await open(list([
      game(1, { name: "Same name", settings: { resolution: "P720", fps: null, bitrateKbps: null, mouse: null } }),
      game(2, { name: "Same name", settings: { resolution: null, fps: null, bitrateKbps: null, mouse: "free" } }),
    ]), <GamesScreen />);
    expect(setupButton(container, 1).getAttribute("aria-label")).toBe("Set up Same name");
    expect(setupButton(container, 2).getAttribute("aria-label")).toBe("Set up Same name");
    expect(setupButton(container, 1)).not.toBe(setupButton(container, 2));
    await click(setupButton(container, 2));
    expect(checked("Resolution")).toBe("Usual");
    expect(checked("Mouse")).toBe("Free");
    bridge.responses.set("games.setSettings", { games: list([game(1), game(2)]), mouseNow: null });
    await click(radio("Resolution", "4K"));
    await wait();
    expect(bridge.lastPayload("games.setSettings")).toEqual({
      id: "steam:2",
      settings: { resolution: "P2160", fps: null, bitrateKbps: null, mouse: "free" },
    });
  });

  it("on a save failure keeps the old choice and tells the owner why", async () => {
    await openSetup(list([game(1)]));
    bridge.failures.set("games.setSettings", new Error(
      "Your changes could not be saved. Check that your disk has space, then try again.",
    ));

    await click(radio("Resolution", "720p"));
    await wait();

    expect(mocks.error).toHaveBeenCalledWith(
      "Could not save your changes",
      "Your changes could not be saved. Check that your disk has space, then try again.",
    );
    expect(checked("Resolution")).toBe("Usual");
  });

  function deferredSettings(
    results: () => { games: GamesStatus; mouseNow: null } | Error = () => ({
      games: list([game(1)]),
      mouseNow: null,
    }),
  ) {
    const sent: GameSettings[] = [];
    const gates: Array<() => void> = [];
    const baseInvoke = bridge.invoke.bind(bridge);
    bridge.invoke = (async (method: string, payload?: unknown) => {
      if (method !== "games.setSettings") return baseInvoke(method, payload);
      sent.push((payload as { settings: GameSettings }).settings);
      await new Promise<void>((resolve) => gates.push(resolve));
      const outcome = results();
      if (outcome instanceof Error) throw outcome;
      return outcome;
    }) as unknown as FakeBridge["invoke"];
    const release = (index: number) =>
      act(async () => {
        gates[index]();
        await new Promise((r) => setTimeout(r, 10));
      });
    return { sent, release };
  }

  it("sends drag changes one after another, keeps the newest and never locks the controls", async () => {
    await openSetup(list([game(1)]));
    const { sent, release } = deferredSettings();

    await click(radio("Quality", "My own"));
    expect(sent).toHaveLength(1);
    expect(sent[0].bitrateKbps).toBe(20000);
    expect(radio("Quality", "Usual")!.disabled).toBe(false);
    expect(radio("Resolution", "720p")!.disabled).toBe(false);

    const slider = () => document.body.querySelector<HTMLInputElement>('input[type="range"]')!;
    const drag = async (value: string) => {
      await act(async () => {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(slider(), value);
        slider().dispatchEvent(new Event("input", { bubbles: true }));
        await new Promise((r) => setTimeout(r, 10));
      });
    };
    await drag("30500");
    expect(slider().value).toBe("30500");
    expect(slider().disabled).toBe(false);
    await drag("40000");
    expect(slider().value).toBe("40000");
    expect(sent).toHaveLength(1);

    await release(0);
    expect(sent).toHaveLength(2);
    expect(sent[1].bitrateKbps).toBe(40000);
    await release(1);
    expect(sent).toHaveLength(2);
  });

  it("after a failed save shows the last settings really saved and drops the rest", async () => {
    await openSetup(list([game(1)]));
    let failNext = false;
    const { sent, release } = deferredSettings(() =>
      failNext ? new Error("no") : { games: list([game(1)]), mouseNow: null },
    );

    await click(radio("Resolution", "720p"));
    await click(radio("Frame rate", "90"));
    expect(sent).toHaveLength(1);

    await release(0);
    expect(sent).toHaveLength(2);
    expect(sent[1]).toMatchObject({ resolution: "P720", fps: 90 });

    failNext = true;
    await click(radio("Resolution", "4K"));
    expect(sent).toHaveLength(2);
    await release(1);

    expect(sent).toHaveLength(2);
    expect(mocks.error).toHaveBeenCalledTimes(1);
    expect(mocks.error).toHaveBeenCalledWith("Could not save your changes", "Try again.");
    expect(checked("Resolution")).toBe("720p");
    expect(checked("Frame rate")).toBe("Usual");
  });

  it("closes at once while saving and still sends the last wanted settings", async () => {
    await openSetup(list([game(1)]));
    const { sent, release } = deferredSettings();

    await click(radio("Mouse", "Locked"));
    await click(radio("Mouse", "Free"));
    expect(sent).toHaveLength(1);
    await act(async () => window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true })));
    expect(dialog()).toBeNull();
    await release(0);
    expect(sent).toHaveLength(2);
    expect(sent[1].mouse).toBe("free");
    await release(1);
    expect(sent).toHaveLength(2);
  });

  it("Done closes at once while saving too", async () => {
    await openSetup(list([game(1)]));
    const { sent, release } = deferredSettings();

    await click(radio("Resolution", "720p"));
    expect(sent).toHaveLength(1);
    const done = [...dialog()!.querySelectorAll("button")].find((b) => b.textContent === "Done")!;
    expect(done.disabled).toBe(false);
    await act(async () => done.click());
    expect(dialog()).toBeNull();
    await release(0);
  });

  it("keeps a saved mouse choice and says when the running stream did not take it now", async () => {
    mocks.state.value = "Streaming";
    await openSetup(list([game(1)], { active: { id: "steam:1", name: "Game 1" } }));
    bridge.responses.set("games.setSettings", {
      games: list([gameWith({ mouse: "free" })], { active: { id: "steam:1", name: "Game 1" } }),
      mouseNow: false,
    });

    await click(radio("Mouse", "Free"));
    await wait();

    expect(mocks.error).toHaveBeenCalledWith("Saved for next time", "The stream did not take the mouse change now.");
    expect(checked("Mouse")).toBe("Free");
  });

  it("says honestly what applies now and what waits for the next connection", async () => {
    mocks.state.value = "Streaming";
    await openSetup(list([game(1)], { active: { id: "steam:1", name: "Game 1" } }));
    expect(dialog()!.textContent).toContain(
      "Picture changes apply the next time you connect for this game. This stream keeps its picture.",
    );
    expect(dialog()!.textContent).toContain("Mouse changes apply now.");

    await act(async () => window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true })));
    expect(dialog()).toBeNull();
    expect(document.activeElement).toBe(setupButton(container, 1));

    mocks.state.value = "Idle";
    const button = setupButton(container, 1);
    button.focus();
    await click(button);
    expect(dialog()!.textContent).toContain("Changes apply the next time you connect to play this game.");
    expect(dialog()!.textContent).not.toContain("Mouse changes apply now");
  });

  it("keeps keyboard focus inside and returns it when Done is pressed", async () => {
    await openSetup(list([game(1)]));
    const active = document.activeElement as HTMLElement;
    expect(dialog()!.contains(active)).toBe(true);
    const inside = [...dialog()!.querySelectorAll<HTMLElement>(
      'button:not([disabled]), input:not([disabled]), [href], [tabindex]:not([tabindex="-1"])',
    )];
    const done = inside[inside.length - 1];
    done.focus();
    await act(async () => window.dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", bubbles: true })));
    expect(dialog()!.contains(document.activeElement)).toBe(true);
    expect(document.activeElement).toBe(inside[0]);
    await click([...dialog()!.querySelectorAll("button")].find((b) => b.textContent === "Done"));
    expect(dialog()).toBeNull();
    expect(document.activeElement).toBe(setupButton(container, 1));
  });

  it("a reopened dialog starts from what is still wanted and joins the same save chain", async () => {
    await openSetup(list([game(1)]));
    const { sent, release } = deferredSettings();

    await click(radio("Resolution", "720p"));
    expect(sent).toHaveLength(1);
    await act(async () => window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true })));
    expect(dialog()).toBeNull();

    const button = setupButton(container, 1);
    button.focus();
    await click(button);
    expect(dialog()).not.toBeNull();
    expect(checked("Resolution")).toBe("720p");

    await click(radio("Mouse", "Locked"));
    expect(sent).toHaveLength(1);
    await release(0);
    expect(sent).toHaveLength(2);
    expect(sent[1]).toEqual({ resolution: "P720", fps: null, bitrateKbps: null, mouse: "locked" });
    await release(1);
    expect(sent).toHaveLength(2);
  });

  it("keeps the pending saves of two games apart", async () => {
    await openSetup(list([game(1), game(2)]));
    const { sent, release } = deferredSettings();

    await click(radio("Resolution", "720p"));
    expect(sent).toHaveLength(1);
    await act(async () => window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true })));
    const button = setupButton(container, 2);
    button.focus();
    await click(button);
    await click(radio("Mouse", "Free"));

    expect(sent).toHaveLength(2);
    expect(sent[1]).toEqual({ resolution: null, fps: null, bitrateKbps: null, mouse: "free" });
    await release(0);
    expect(sent).toHaveLength(2);
    await release(1);
    expect(sent).toHaveLength(2);
  });

  it("tells the owner when a save fails after the dialog was closed", async () => {
    await openSetup(list([game(1)]));
    const { sent, release } = deferredSettings(() => new Error("no"));

    await click(radio("Resolution", "720p"));
    expect(sent).toHaveLength(1);
    await act(async () => window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true })));
    expect(dialog()).toBeNull();
    await release(0);

    expect(sent).toHaveLength(1);
    expect(mocks.error).toHaveBeenCalledWith("Could not save your changes", "Try again.");
  });

  it("offers a frame rate above the cloud PC's limit as a disabled choice", async () => {
    mocks.caps.known = true;
    mocks.caps.maxFps = 144;
    await openSetup(list([game(1)]));
    const tooHigh = radio("Frame rate", "240")!;
    expect(tooHigh.getAttribute("aria-disabled")).toBe("true");
    expect(radio("Frame rate", "144")!.getAttribute("aria-disabled")).toBeNull();
    await click(tooHigh);
    expect(bridge.invoked("games.setSettings")).toHaveLength(0);
  });
});
