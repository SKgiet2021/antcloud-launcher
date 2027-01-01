// @vitest-environment jsdom
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/nova/platform", async (original) => ({ ...(await original<object>()), usePlatform: () => true }));

import { SecondDisplayPilot } from "@/components/nova/SecondDisplayPilot";
import { GameShelf } from "@/components/nova/GameShelf";
import { GamesScreen } from "@/components/nova/screens/GamesScreen";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
let root: Root | null = null;

/** Draws it, lets the answers from the bridge arrive, and gives back the page. */
async function show(node: ReactNode): Promise<HTMLElement> {
  const host = document.body.appendChild(document.createElement("div"));
  root = createRoot(host);
  await act(async () => root!.render(<MemoryRouter>{node}</MemoryRouter>));
  await act(async () => new Promise((done) => setTimeout(done, 30)));
  return host;
}

function bridge(state: string) {
  const invoke = vi.fn(async (method: string) => {
    if (method === "link.status") return { available: true, state, canSignIn: false };
    if (method === "games.list") return { helper: "unknown", games: [], pending: null };
    if (method === "secondDisplay.status")
      return { running: false, state: "notReady", reason: "linkOff", pin: null };
    return null;
  });
  (window as unknown as { nova?: unknown }).nova = { invoke, on: () => () => {} };
  return invoke;
}

afterEach(() => {
  act(() => root?.unmount());
  document.body.innerHTML = "";
  delete (window as unknown as { nova?: unknown }).nova;
});

describe("someone who never set the extras up", () => {
  it("sees no promise of games on the home page", async () => {
    const invoke = bridge("off");
    const page = await show(<GameShelf />);
    expect(invoke).toHaveBeenCalledWith("link.status");
    expect(invoke).toHaveBeenCalledWith("games.list");
    expect(page.textContent).toBe("");
  });

  it("reads on the games page where the setup is", async () => {
    bridge("sign-in");
    const page = await show(<GamesScreen />);
    expect(page.textContent).toContain("one-time setup");
    expect(page.textContent).not.toContain("half a minute");
  });

  it("still reads when the games come, once the link is set up", async () => {
    bridge("waiting");
    expect((await show(<GamesScreen />)).textContent).toContain("half a minute");
  });

  it("says the second display waits for the private link on this Mac", async () => {
    const invoke = bridge("off");
    const page = await show(<SecondDisplayPilot />);
    expect(invoke).toHaveBeenCalledWith("secondDisplay.status");
    expect(page.textContent).toContain("The private link isn't connected yet.");
    expect(page.querySelector("button")!.textContent).toBe("Try again");
  });
});
