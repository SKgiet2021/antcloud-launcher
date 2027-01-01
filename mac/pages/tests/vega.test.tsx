import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation } from "react-router-dom";
import { defaultSettings } from "@/lib/nova/assemble";
import type { NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: null as unknown,
  setSettings: vi.fn(),
  connect: vi.fn(),
  requestStop: vi.fn(),
  goStart: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/nova/useNova")>()),
  useNova: () => mocks.state,
  nova: { setSettings: mocks.setSettings, connect: mocks.connect },
}));
vi.mock("@/lib/nova/sessionActions", () => ({ requestStop: mocks.requestStop, goStart: mocks.goStart }));

import { Vega, VEGA_EVENT } from "@/components/nova/Vega";
import { answer, gbPerHour, insights, lighter, wantedPicture } from "@/components/nova/vegaBrain";

const NOW = new Date(2026, 11, 24, 20, 0);

type Patch = Partial<Omit<NovaState, "snapshot">> & { snapshot?: Partial<NovaState["snapshot"]> };
function state(patch: Patch = {}): NovaState {
  return {
    plan: {},
    now: NOW,
    resetAt: new Date(2026, 11, 30, 9, 0),
    remaining: 1287,
    totalMinutes: 2400,
    reserveMinutes: 60,
    projection: { kind: "none" },
    settings: { ...defaultSettings(), clipboardSync: true },
    stream: null,
    heldSec: 0,
    idleSec: 0,
    capsKnown: false,
    caps: { maxFps: 0 },
    launcherVersion: "1.2.3",
    ...patch,
    snapshot: { state: "Idle", queuePosition: null, streamFailure: null, ...patch.snapshot },
  } as unknown as NovaState;
}

const said = (r: { title: string; text?: string }) => `${r.title}. ${r.text ?? ""}`;
const labels = (r: { buttons?: { label: string }[] }) => (r.buttons ?? []).map((b) => b.label);

describe("what Vega says by herself", () => {
  it("divides the time that is left over the days until the reset", () => {
    const [first] = insights(state(), true);
    // 1287 minutes over six days.
    expect(first.title).toBe("You can play 3h 35m a day");
    expect(first.text).toContain("21h 27m");
    expect(first.urgent).toBeFalsy();
    expect(labels(first)).toEqual(["Start PC"]);
  });

  it("warns when the present pace is too fast, and says which pace would do", () => {
    const [first] = insights(
      state({ projection: { kind: "short", pace: 400, zeroAt: new Date(2026, 11, 27, 12, 0) } }),
      true,
    );
    expect(first.urgent).toBe(true);
    expect(said(first)).toMatch(/runs out on Sun 27 Dec.*6h 40m a day.*under 3h 35m/);
  });

  it("never offers to start a PC without a plan or time", () => {
    for (const s of [state({ totalMinutes: 0, remaining: 0 }), state({ remaining: 0 })]) {
      const all = insights(s, true);
      expect(all[0].urgent).toBe(true);
      expect(all.flatMap(labels)).not.toContain("Start PC");
      expect(labels(answer("start my pc", s, true))).not.toContain("Start PC");
    }
  });

  it("puts a PC that is still on before the plan", () => {
    const [first] = insights(state({ snapshot: { state: "KeepAlive" }, heldSec: 5400, idleSec: 5400 }), true);
    expect(said(first)).toContain("1h 30m");
    expect(labels(first)).toEqual(["Connect", "Stop PC"]);
  });

  it("names a place in line only when Antcloud gave one", () => {
    const waiting = (queuePosition: number) => insights(state({ snapshot: { state: "Starting", queuePosition } }), true)[0];
    expect(said(waiting(3))).toContain("number 3 in line");
    // -1: every PC is in use, but nobody said how long the line is.
    expect(waiting(-1).title).toBe("Every PC is in use");
    expect(said(waiting(-1))).not.toMatch(/-1|number/);
    expect(labels(waiting(-1))).toEqual(["Cancel start"]);
  });

  it("judges an open stream by its own numbers", () => {
    const open = (stream: object) => insights(state({ snapshot: { state: "Streaming" }, stream: stream as never }), true)[0];
    expect(open({ latencyMs: 40, decodingFps: 60, networkDropPercent: 0 }).title).toBe("Your stream runs well");
    expect(open({ latencyMs: 140, networkDropPercent: 0 }).title).toContain("140 ms");
    expect(open({ latencyMs: 40, networkDropPercent: 5 }).title).toContain("lost");
    // Nothing measured yet: no numbers are made up.
    expect(open({ latencyMs: null }).text).toBeUndefined();
  });

  it("survives a missing or far away reset date", () => {
    for (const resetAt of [null, new Date(NaN), new Date(9999, 11, 31)]) {
      const text = insights(state({ resetAt }), true).map(said).join(" ");
      expect(text).toContain("21h 27m");
      expect(text).not.toMatch(/NaN|undefined|Unknown|9999/);
    }
  });
});

describe("what Vega answers", () => {
  it.each([
    ["how much time do i have left?", "You can play"],
    ["Why is it lagging?", "internet"],
    ["how do I lock the mouse", "⌃⌥⇧L"],
    ["turn on my microphone", "microphone"],
    ["how do i leave the stream", "⌃⌥⇧Q"],
    ["can i copy text from my mac", "Copy here"],
    ["how much data does it use", "9 GB an hour"],
    ["my picture is blurry", "20 Mbps"],
    ["who are you", "Vega"],
    ["is there a shortcut list", "list"],
    ["what is the meaning of life", "I don't know"],
  ])("%s", (question, expected) => {
    expect(said(answer(question, state(), true))).toContain(expected);
  });

  it("reads a picture out of plain words and asks before changing it", () => {
    expect(wantedPicture("make it 1440p at 120 fps and 40 mbps")).toEqual({
      patch: { resolution: "P1440", fps: 120, bitrateKbps: 40_000 },
      words: expect.stringMatching(/120 fps, 40 Mbps/),
    });
    expect(wantedPicture("4k please")?.patch.resolution).toBe("P2160");
    expect(wantedPicture("i have 60 minutes")).toBeNull();
    expect(wantedPicture("500 mbps")).toBeNull();
    const reply = answer("use 720p", state(), true);
    expect(reply.buttons?.[0].act).toEqual({ do: "set", patch: { resolution: "P720", preset: "Custom" }, saved: "720p" });
  });

  it("does not offer more pictures a second than the PC can make", () => {
    const n = state({ capsKnown: true, caps: { maxFps: 60 } as never });
    expect(answer("120 fps", n, true).title).toContain("up to 60 fps");
  });

  it("goes down one step at a time, then stops", () => {
    let s = { ...defaultSettings(), fps: 120, bitrateKbps: 40_000 };
    const steps: string[] = [];
    for (let i = 0; i < 9; i += 1) {
      const next = lighter(s);
      if (!next || next.act.do !== "set") break;
      steps.push(next.label);
      s = { ...s, ...next.act.patch };
    }
    expect(steps).toEqual(["Use 60 fps", "Use 24 Mbps", "Use 14 Mbps", "Use 8 Mbps", "Use 720p"]);
    expect(gbPerHour(20_000)).toBe(9);
  });
});

describe("her panel", () => {
  let root: Root;
  let host: HTMLDivElement;
  const Where = () => <i id="where">{useLocation().pathname}</i>;
  const button = (name: string) =>
    [...host.querySelectorAll("button")].find((b) => b.textContent === name || b.getAttribute("aria-label") === name)!;
  const click = (el: Element) => act(async () => (el as HTMLElement).click());

  const render = async (n: NovaState) => {
    mocks.state = n;
    await act(async () =>
      root.render(
        <MemoryRouter>
          <Where />
          <Vega />
        </MemoryRouter>,
      ),
    );
  };

  beforeEach(() => {
    vi.clearAllMocks();
    mocks.setSettings.mockResolvedValue(true);
    host = document.body.appendChild(document.createElement("div"));
    root = createRoot(host);
  });
  afterEach(async () => {
    await act(async () => root.unmount());
    host.remove();
  });

  it("stays a single button until it is asked for", async () => {
    await render(state());
    expect(host.querySelectorAll("button")).toHaveLength(1);
    await click(button("Ask Vega"));
    expect(host.querySelector("[role=dialog]")).toBeTruthy();
    expect(document.activeElement?.getAttribute("aria-label")).toBe("Ask Vega");
  });

  it("closes with Escape and keeps the page", async () => {
    await render(state());
    await act(async () => void window.dispatchEvent(new Event(VEGA_EVENT)));
    const page = vi.fn();
    window.addEventListener("keydown", page);
    await act(async () => void window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", cancelable: true })));
    window.removeEventListener("keydown", page);
    expect(host.querySelector("[role=dialog]")).toBeNull();
    expect(page).not.toHaveBeenCalled();
  });

  it("changes a setting only on a click, and says when it was not saved", async () => {
    await render(state());
    await click(button("Ask Vega"));
    const field = host.querySelector("input")!;
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(field, "1440p");
      field.dispatchEvent(new Event("input", { bubbles: true }));
    });
    await act(async () => void host.querySelector("form")!.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true })));
    expect(mocks.setSettings).not.toHaveBeenCalled();
    mocks.setSettings.mockResolvedValue(false);
    await click(button("Switch"));
    expect(mocks.setSettings).toHaveBeenCalledWith({ resolution: "P1440", preset: "Custom" });
    expect(host.textContent).toContain("That was not saved");
  });

  it("starts, stops and moves through the app's own ways", async () => {
    await render(state());
    await click(button("Ask Vega"));
    await click(button("Start PC"));
    expect(mocks.goStart).toHaveBeenCalledTimes(1);
    expect(host.querySelector("[role=dialog]")).toBeNull();

    await render(state({ snapshot: { state: "Ready" } }));
    await click(button("Ask Vega"));
    await click(button("Stop PC"));
    expect(mocks.requestStop).toHaveBeenCalledTimes(1);

    await render(state());
    await click(button("Ask Vega"));
    await click(button("Is my internet fast enough?"));
    await click(button("Test my internet"));
    expect(host.querySelector("#where")?.textContent).toBe("/speedtest");
  });

  it("shows the dot until it has been looked at", async () => {
    await render(state({ remaining: 45 }));
    expect(host.querySelector(".vega-dot")).toBeTruthy();
    await click(button("Vega: Only 45m left"));
    await click(host.querySelector(".vega-face")!);
    expect(host.querySelector(".vega-dot")).toBeNull();
    await render(state({ remaining: 44 }));
    expect(host.querySelector(".vega-dot")).toBeNull();
    await render(state({ remaining: 0 }));
    expect(host.querySelector(".vega-dot")).toBeTruthy();
  });
});
