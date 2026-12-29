import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { defaultSchedule } from "@/lib/nova/assemble";

import { fmtTime } from "@/lib/nova/format";
const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  pushToast: vi.fn(),
  nova: { skipNextStart: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => mocks.state,
    nova: mocks.nova,
    toast: mocks.toast,
    pushToast: mocks.pushToast,
  };
});

import { NextStartCard } from "@/components/nova/NextStartCard";

const NOW = new Date(2026, 11, 30, 10, 0, 0);
let root: Root | null = null;
let container: HTMLDivElement | null = null;
const tick = (ms = 40) => vi.advanceTimersByTimeAsync(ms);

async function cleanup() {
  if (root) {
    await act(async () => root?.unmount());
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
}

async function mount(node: ReactNode = <NextStartCard />) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(node);
    await tick();
  });
  return container!;
}

function schedule(over: Record<string, unknown> = {}) {
  return {
    ...defaultSchedule(),
    enabled: true,
    nextStartAt: new Date(2026, 11, 30, 19, 50, 0).toISOString(),
    nextReadyAt: new Date(2026, 11, 30, 20, 0, 0).toISOString(),
    ...over,
  };
}

const ready = () => new Date(2026, 11, 30, 20, 0, 0).toISOString();
const nextWeek = () => new Date(2027, 0, 6, 20, 0, 0).toISOString();

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(NOW);
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.pushToast.mockReset();
  mocks.state = { now: NOW, schedule: schedule() };
  mocks.nova.skipNextStart.mockResolvedValue({
    ...schedule({ nextStartAt: null, nextReadyAt: null }),
  });
});

afterEach(async () => {
  await cleanup();
  vi.useRealTimers();
});

describe("Home next start card", () => {
  it("shows the next start and when it is ready, with a named skip button", async () => {
    const target = await mount();

    expect(target.textContent).toContain("Next start");
    expect(target.textContent).toContain(`Today at ${fmtTime(new Date(2026, 11, 30, 19, 50))}`);
    expect(target.textContent).toContain(`Ready at ${fmtTime(new Date(2026, 11, 30, 20, 0))}`);
    const skip = [...target.querySelectorAll("button")].find(
      (b) => b.textContent?.trim() === "Skip once",
    )!;
    expect(skip.getAttribute("aria-label")).toBe(`Skip the start on Today at ${fmtTime(new Date(2026, 11, 30, 19, 50))}`);
  });

  it("hides when off, without a next time, or once the start has begun", async () => {
    for (const scheduleValue of [
      { ...schedule(), enabled: false },
      { ...schedule(), nextStartAt: null, nextReadyAt: null },
      {
        ...schedule(),
        nextStartAt: new Date(2026, 11, 30, 9, 50, 0).toISOString(),
      },
    ]) {
      mocks.state = { now: NOW, schedule: scheduleValue };
      const target = await mount();
      expect(target.textContent).toBe("");
      await cleanup();
    }
  });

  it("skips only this occurrence and offers Undo in the toast", async () => {
    const skipped = schedule({
      mode: "weekly",
      nextStartAt: new Date(2027, 0, 6, 19, 50, 0).toISOString(),
      nextReadyAt: nextWeek(),
    });
    mocks.nova.skipNextStart.mockResolvedValueOnce(skipped);
    mocks.nova.skipNextStart.mockResolvedValueOnce({
      ...skipped,
      nextStartAt: new Date(2026, 11, 30, 19, 50, 0).toISOString(),
      nextReadyAt: ready(),
    });
    const target = await mount();
    const skip = target.querySelector("button")!;

    await act(async () => {
      skip.click();
      await tick();
    });

    expect(mocks.nova.skipNextStart).toHaveBeenCalledWith(ready());
    expect(mocks.pushToast).toHaveBeenCalledWith(
      expect.objectContaining({
        kind: "ok",
        title: "Skipped this start",
        body: `Next start is Wed 6 Jan at ${fmtTime(new Date(2026, 11, 30, 19, 50))}.`,
        action: expect.objectContaining({ label: "Undo" }),
      }),
    );
    const toast = mocks.pushToast.mock.calls[0][0];
    await act(async () => {
      toast.action.run();
      await tick();
    });
    expect(mocks.nova.skipNextStart).toHaveBeenLastCalledWith(ready(), true);
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Start put back",
      `Next start is Today at ${fmtTime(new Date(2026, 11, 30, 19, 50))}.`,
    );
  });

  it("says no more starts are set after skipping a once-only start", async () => {
    mocks.nova.skipNextStart.mockResolvedValueOnce({
      ...schedule({ mode: "once" }),
      nextStartAt: null,
      nextReadyAt: null,
    });
    const target = await mount();
    await act(async () => {
      target.querySelector("button")!.click();
      await tick();
    });

    expect(mocks.pushToast).toHaveBeenCalledWith(
      expect.objectContaining({ body: "No more starts are set." }),
    );
  });

  it("explains a start that has already begun and otherwise says to try again", async () => {
    mocks.nova.skipNextStart
      .mockRejectedValueOnce(new Error("scheduleStale"))
      .mockRejectedValueOnce(new Error("weirdCode"));
    let target = await mount();

    await act(async () => {
      target.querySelector("button")!.click();
      await tick();
    });
    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Could not skip this start",
      "It has already begun or passed.",
    );

    await cleanup();
    mocks.toast.error.mockReset();
    mocks.state = { now: NOW, schedule: schedule() };
    target = await mount();
    await act(async () => {
      target.querySelector("button")!.click();
      await tick();
    });
    expect(mocks.toast.error).toHaveBeenCalledWith("Could not skip this start", "Try again.");
  });
});
