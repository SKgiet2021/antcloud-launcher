import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  stop: vi.fn(),
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: { stop: mocks.stop }, toast: mocks.toast };
});
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { LaunchScreen } from "@/components/nova/screens/LaunchScreen";
import { CooldownScreen } from "@/components/nova/screens/CooldownScreen";
import { requestStartOver, startAgainPending, takeStartAgain } from "@/lib/nova/sessionActions";

let root: Root;
let box: HTMLDivElement;
let base: NovaState;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-24T01:00:00Z"));
  base = new MockSessionController().state;
  mocks.stop.mockReset().mockResolvedValue(undefined);
  mocks.toast.error.mockReset();
  takeStartAgain();
  box = document.body.appendChild(document.createElement("div"));
  root = createRoot(box);
});
afterEach(async () => {
  await act(async () => root.unmount());
  box.remove();
  vi.useRealTimers();
});

const phase = (state: string, more = {}) => {
  mocks.state = {
    ...base,
    queuePosition: null,
    bootStep: 2,
    phaseSince: Date.now(),
    snapshot: { ...base.snapshot, state, error: null },
    ...more,
  };
};
const show = (page: React.ReactNode) =>
  act(async () => root.render(<MemoryRouter>{page}</MemoryRouter>));
const pass = (ms: number) => act(async () => void (await vi.advanceTimersByTimeAsync(ms)));
const button = (text: string) =>
  [...box.querySelectorAll("button")].find((b) => b.textContent?.includes(text));

describe("a start that takes too long", () => {
  it("counts the time and offers to start over only after two minutes", async () => {
    phase("Booting");
    await show(<LaunchScreen />);
    await pass(65_000);
    expect(box.textContent).toContain("1:05 so far, usually about a minute");
    expect(button("Start over")).toBeUndefined();

    await pass(56_000);
    expect(box.textContent).toContain("taking longer than usual");
    await act(async () => button("Start over")!.click());
    expect(mocks.stop).toHaveBeenCalledTimes(1);
    expect(startAgainPending()).toBe(true);
  });

  it("says a new start follows, and lets the user call it off", async () => {
    await requestStartOver();
    phase("Cooldown", { cooldownSecLeft: 40 });
    await show(<CooldownScreen />);
    expect(box.textContent).toContain("a new start begins by itself");
    await act(async () => button("Don't start again")!.click());
    expect(startAgainPending()).toBe(false);
    expect(box.textContent).toContain("then you can start it again");
  });

  it("says one second at most on the cooldown page", async () => {
    phase("Cooldown", { cooldownSecLeft: 1 });
    await show(<CooldownScreen />);
    expect(box.textContent).toContain("1second at most");
    expect(box.textContent).not.toContain("seconds at most");
  });

  it("forgets the wish when the PC could not be stopped", async () => {
    mocks.stop.mockRejectedValue(new Error("no answer"));
    await requestStartOver();
    expect(startAgainPending()).toBe(false);
    expect(mocks.toast.error).toHaveBeenCalled();
  });

  it("is read once, so it can never start a second PC later", async () => {
    await requestStartOver();
    expect(takeStartAgain()).toBe(true);
    expect(takeStartAgain()).toBe(false);
  });
});

describe("the receipt on the cooldown page", () => {
  const session = (endedAgoSec: number) => ({
    ...base.recent[0],
    minutes: 62,
    held: 0,
    start: new Date(Date.now() - endedAgoSec * 1000 - 62 * 60_000),
  });

  it("is about the session that just ended", async () => {
    phase("Cooldown", { cooldownSecLeft: 40, recent: [session(50)] });
    await show(<CooldownScreen />);
    expect(box.textContent).toContain("Plan time used1h 02m");
  });

  it("does not show an older session after a start that was cancelled", async () => {
    phase("Cooldown", { cooldownSecLeft: 40, recent: [session(3 * 3600)] });
    await show(<CooldownScreen />);
    expect(box.textContent).not.toContain("Plan time used");
  });
});
