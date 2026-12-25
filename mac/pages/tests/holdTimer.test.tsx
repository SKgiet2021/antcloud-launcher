import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import type { ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { HoldTimer } from "@/components/nova/HoldTimer";
import { FakeBridge } from "./fakeBridge";

const NOW = new Date("2026-12-19T12:00:00.000Z");

let bridge: FakeBridge;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(NOW);
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
});

afterEach(() => {
  if (root) {
    act(() => root?.unmount());
  }
  container?.remove();
  root = null;
  container = null;
  delete (window as unknown as { nova?: FakeBridge }).nova;
  vi.useRealTimers();
});

async function settle(): Promise<void> {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

async function mount(node: ReactNode = <HoldTimer />): Promise<HTMLDivElement> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(node);
  });
  await settle();
  return container;
}

function button(target: HTMLElement, text: string): HTMLButtonElement {
  const match = Array.from(target.querySelectorAll("button")).find(
    (item) => item.textContent?.trim() === text,
  );
  if (!match) throw new Error(`Missing button ${JSON.stringify(text)}`);
  return match;
}

async function click(target: HTMLElement, text: string): Promise<void> {
  await act(async () => {
    button(target, text).dispatchEvent(new MouseEvent("click", { bubbles: true }));
  });
  await settle();
}

function stopIn(minutes: number): { stopAt: string } {
  return { stopAt: new Date(NOW.getTime() + minutes * 60_000).toISOString() };
}

describe("HoldTimer host contract", () => {
  it("renders nothing when the bridge or timer method is unavailable", async () => {
    delete (window as unknown as { nova?: FakeBridge }).nova;
    let target = await mount();
    expect(target.textContent).toBe("");

    act(() => root?.unmount());
    target.remove();
    root = null;
    container = null;

    (window as unknown as { nova: FakeBridge }).nova = bridge;
    bridge.failures.set("holdTimer.get", new Error("holdTimerUnsupported"));
    target = await mount();
    expect(target.textContent).toBe("");
    expect(bridge.invoked("holdTimer.set")).toHaveLength(0);
  });

  it("shows a running timer and counts down without changing it", async () => {
    bridge.responses.set("holdTimer.get", { stopAt: "2026-12-19T12:01:30.000Z" });
    const target = await mount();

    expect(target.textContent).toContain("Turns off in 1m 30s");
    expect(target.textContent).toContain("Save your work");
    expect(target.textContent).toContain("Connecting cancels this");
    expect(button(target, "Off").getAttribute("aria-pressed")).toBe("false");
    expect(bridge.invoked("holdTimer.get")).toHaveLength(1);
    expect(bridge.invoked("holdTimer.set")).toHaveLength(0);

    act(() => vi.advanceTimersByTime(1000));
    expect(target.textContent).toContain("Turns off in 1m 29s");
  });

  it("is off until a time is picked, and one click sets exactly that time", async () => {
    bridge.responses.set("holdTimer.get", { stopAt: null });
    bridge.responses.set("holdTimer.set", stopIn(60));
    const target = await mount();

    expect(button(target, "Off").getAttribute("aria-pressed")).toBe("true");
    expect(target.textContent).not.toContain("Turns off in");
    expect(bridge.invoked("holdTimer.set")).toHaveLength(0);

    await click(target, "1 hour");
    expect(bridge.invoked("holdTimer.set")).toHaveLength(1);
    expect(bridge.lastPayload("holdTimer.set")).toEqual({ minutes: 60 });
    expect(target.textContent).toContain("Turns off in 1h 00m 00s");
    expect(button(target, "1 hour").getAttribute("aria-pressed")).toBe("true");
    expect(button(target, "Off").getAttribute("aria-pressed")).toBe("false");
  });

  it("turns off with minutes 0", async () => {
    bridge.responses.set("holdTimer.get", stopIn(30));
    bridge.responses.set("holdTimer.set", { stopAt: null });
    const target = await mount();
    expect(target.textContent).toContain("Turns off in 30m 00s");

    await click(target, "Off");
    expect(bridge.lastPayload("holdTimer.set")).toEqual({ minutes: 0 });
    expect(target.textContent).not.toContain("Turns off in");
    expect(button(target, "Off").getAttribute("aria-pressed")).toBe("true");
  });

  it("stays off and says so when setting a time fails", async () => {
    bridge.responses.set("holdTimer.get", { stopAt: null });
    bridge.failures.set("holdTimer.set", new Error("host unavailable"));
    const target = await mount();

    await click(target, "30 min");
    expect(bridge.lastPayload("holdTimer.set")).toEqual({ minutes: 30 });
    expect(target.querySelector('[role="alert"]')?.textContent).toContain("Couldn’t set the timer");
    expect(target.textContent).not.toContain("Turns off in");
    expect(button(target, "30 min").getAttribute("aria-pressed")).toBe("false");
    expect(button(target, "Off").getAttribute("aria-pressed")).toBe("true");
  });

  it("keeps showing the real timer when turning it off fails", async () => {
    bridge.responses.set("holdTimer.get", stopIn(30));
    bridge.responses.set("holdTimer.set", stopIn(30));
    const target = await mount();

    await click(target, "Off");
    expect(target.querySelector('[role="alert"]')?.textContent).toContain("Couldn’t turn the timer off");
    expect(target.textContent).toContain("Turns off in 30m 00s");
    expect(button(target, "Off").getAttribute("aria-pressed")).toBe("false");
  });
});
