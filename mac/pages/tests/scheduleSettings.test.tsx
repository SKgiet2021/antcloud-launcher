import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

import { fmtTime } from "@/lib/nova/format";
import { startsNow } from "@/lib/nova/schedule";
const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  toast: { info: vi.fn(), ok: vi.fn(), warn: vi.fn(), error: vi.fn() },
  nova: {
    setSettings: vi.fn(),
    applyPreset: vi.fn(),
    setSchedule: vi.fn(),
    skipNextStart: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova, toast: mocks.toast };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

async function cleanupRender() {
  if (root) {
    await act(async () => {
      root?.unmount();
    });
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
}

async function render(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(node);
    await tick();
  });
  return container;
}

function buttonBy(label: string): HTMLButtonElement {
  const button = [...document.querySelectorAll("button")].find(
    (b) => b.getAttribute("aria-label") === label || b.textContent?.trim() === label,
  );
  expect(button, `button "${label}"`).toBeTruthy();
  return button as HTMLButtonElement;
}

function controlBy(label: string): HTMLInputElement | HTMLSelectElement | HTMLButtonElement {
  const control = [...document.querySelectorAll("button, input, select")].find(
    (element) => element.getAttribute("aria-label") === label,
  );
  expect(control, `control "${label}"`).toBeTruthy();
  return control as HTMLInputElement | HTMLSelectElement | HTMLButtonElement;
}

async function click(element: HTMLElement) {
  await act(async () => {
    element.click();
    await tick();
  });
}

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  mocks.nova.setSchedule.mockResolvedValue(baseState.schedule);
  mocks.state = {
    ...baseState,
    demo: false,
    now: new Date(2026, 11, 30, 10, 0, 0),
    settings: { ...baseState.settings },
    snapshot: { ...baseState.snapshot },
    schedule: { ...baseState.schedule, days: [...baseState.schedule.days] },
  };
});

afterEach(async () => {
  await cleanupRender();
});

async function openSchedule() {
  await render(
    <MemoryRouter>
      <SettingsScreen />
    </MemoryRouter>,
  );
  await click(buttonBy("Ready at a time"));
}

describe("Settings → Ready at a time", () => {
  it("is off by default and says what the timer needs", async () => {
    await openSchedule();

    expect(buttonBy("Start my PC at a set time").getAttribute("aria-checked")).toBe("false");
    const text = document.body.textContent ?? "";
    expect(text).toContain("Ready at a time");
    expect(text).toContain(
      "Start your cloud PC before the time you pick, so it is ready to play. This uses plan time.",
    );
    expect(text).toContain(
      "Antcloud must be open and your Mac awake at that time. Closing the Antcloud window is fine; quitting it is not. Antcloud cannot wake your Mac or open itself.",
    );
    expect(text).toContain(
      "It won’t start while a session is running, when a sign-in is needed, or when fewer than 30 minutes are left. If it misses the time, it starts only up to 15 minutes after the ready time.",
    );
    expect((controlBy("Ready at") as HTMLInputElement).value).toBe("20:00");
    expect(controlBy("Ready at").tagName).toBe("INPUT");
    expect(document.body.textContent).not.toContain("Next start");
  });

  it("turns on once at the next 8:00 PM that is still ahead", async () => {
    await openSchedule();

    await click(buttonBy("Start my PC at a set time"));

    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);
    expect(mocks.nova.setSchedule).toHaveBeenCalledWith({
      enabled: true,
      mode: "once",
      time: "20:00",
      date: "2026-12-30",
      days: [],
      leadMinutes: 10,
      unusedMinutes: 20,
    });
  });

  it("defaults once to tomorrow when today's start time has passed", async () => {
    mocks.state.now = new Date(2026, 11, 30, 19, 55, 0);
    await openSchedule();

    await click(buttonBy("Start my PC at a set time"));

    expect(mocks.nova.setSchedule).toHaveBeenCalledWith(
      expect.objectContaining({ date: "2026-12-31" }),
    );
  });

  it("saves a weekly day without sending a date", async () => {
    mocks.state.schedule = {
      ...mocks.state.schedule,
      enabled: true,
      mode: "weekly",
      date: null,
      days: [],
    };
    await openSchedule();

    expect(document.body.textContent).toContain("Pick at least one day.");
    await click(buttonBy("Wednesday"));

    expect(mocks.nova.setSchedule).toHaveBeenCalledWith({
      enabled: true,
      mode: "weekly",
      time: "20:00",
      date: null,
      days: [3],
      leadMinutes: 10,
      unusedMinutes: 20,
    });
  });

  it("shows the next start and when it is ready", async () => {
    mocks.state.schedule = {
      ...mocks.state.schedule,
      enabled: true,
      nextStartAt: new Date(2026, 11, 30, 19, 50, 0).toISOString(),
      nextReadyAt: new Date(2026, 11, 30, 20, 0, 0).toISOString(),
    };
    await openSchedule();

    const text = document.body.textContent ?? "";
    expect(text).toContain("Next start");
    expect(text).toContain(`Today at ${fmtTime(new Date(2026, 11, 30, 19, 50))}`);
    expect(text).toContain(`Ready at ${fmtTime(new Date(2026, 11, 30, 20, 0))}`);
  });

  it("keeps the old schedule and says so when saving fails", async () => {
    mocks.nova.setSchedule.mockRejectedValueOnce(new Error("scheduleNotSaved"));
    await openSchedule();

    await click(buttonBy("Start my PC at a set time"));

    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Schedule not saved",
      "Nothing was changed. Try again.",
    );
    expect(buttonBy("Start my PC at a set time").getAttribute("aria-checked")).toBe("false");
  });

  it("disables the controls and says so in the demo", async () => {
    mocks.state.demo = true;
    await openSchedule();

    const text = document.body.textContent ?? "";
    expect(text).toContain("The demo can’t start your PC at a time.");
    expect(controlBy("Start my PC at a set time")).toHaveProperty("disabled", true);
    expect(controlBy("Ready at")).toHaveProperty("disabled", true);
    expect(controlBy("Date")).toHaveProperty("disabled", true);
    expect(controlBy("Start before")).toHaveProperty("disabled", true);
    expect(controlBy("Turn off if unused after")).toHaveProperty("disabled", true);
  });

  it("offers the chosen start-early and unused times", async () => {
    await openSchedule();
    const lead = controlBy("Start before") as HTMLSelectElement;
    const unused = controlBy("Turn off if unused after") as HTMLSelectElement;
    expect([...lead.options].map((o) => o.textContent)).toEqual([
      "5 minutes",
      "10 minutes",
      "15 minutes",
      "20 minutes",
      "30 minutes",
    ]);
    expect([...unused.options].map((o) => o.textContent)).toEqual([
      "10 minutes",
      "15 minutes",
      "20 minutes",
      "30 minutes",
      "45 minutes",
      "60 minutes",
    ]);
    expect(unused.value).toBe("20");
  });

  async function type(label: string, ...values: string[]) {
    const input = controlBy(label) as HTMLInputElement;
    const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
    for (const value of values) {
      await act(async () => {
        setValue.call(input, value);
        input.dispatchEvent(new Event("input", { bubbles: true }));
        await tick(20);
      });
      expect(input.value).toBe(value);
      expect(input.disabled).toBe(false);
    }
    return input;
  }

  it("saves a typed time once, after the last digit", async () => {
    await openSchedule();
    await type("Ready at", "03:00", "03:02", "03:24");
    expect(mocks.nova.setSchedule).not.toHaveBeenCalled();

    await act(async () => tick(1100));

    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);
    expect(mocks.nova.setSchedule).toHaveBeenCalledWith(expect.objectContaining({ time: "03:24" }));
  });

  it("saves at once when the field is left, and keeps a click made meanwhile", async () => {
    let finish = () => {};
    mocks.nova.setSchedule.mockImplementationOnce(
      () => new Promise<void>((resolve) => (finish = resolve)),
    );
    await openSchedule();
    const input = await type("Ready at", "15:24");
    await act(async () => {
      input.dispatchEvent(new FocusEvent("focusout", { bubbles: true }));
      await tick();
    });
    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);

    await click(buttonBy("Start my PC at a set time"));
    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);
    await act(async () => {
      finish();
      await tick();
    });

    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(2);
    expect(mocks.nova.setSchedule).toHaveBeenLastCalledWith(
      expect.objectContaining({ time: "15:24", enabled: true }),
    );
  });

  it("says the last change was not saved when a later send fails", async () => {
    let finish = () => {};
    mocks.nova.setSchedule.mockImplementationOnce(
      () => new Promise<void>((resolve) => (finish = resolve)),
    );
    mocks.nova.setSchedule.mockRejectedValueOnce(new Error("scheduleNotSaved"));
    await openSchedule();
    const input = await type("Ready at", "15:24");
    await act(async () => {
      input.dispatchEvent(new FocusEvent("focusout", { bubbles: true }));
      await tick();
    });
    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);

    await click(buttonBy("Start my PC at a set time"));
    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);
    await act(async () => {
      finish();
      await tick();
    });

    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(2);
    expect(mocks.toast.error).toHaveBeenCalledWith(
      "Schedule not saved",
      "Your last change was not saved. Try again.",
    );
  });

  it("waits longer with a time that would start the PC at once, and keeps it while typing", async () => {
    mocks.state.schedule = {
      ...baseState.schedule,
      enabled: true,
      mode: "once",
      date: "2026-12-30",
      time: "20:00",
      leadMinutes: 10,
      days: [],
    };
    await openSchedule();
    const input = controlBy("Ready at") as HTMLInputElement;
    await act(async () => {
      input.dispatchEvent(new FocusEvent("focusin", { bubbles: true }));
      await tick();
    });
    await type("Ready at", "10:05"); // on the way to 10:45; it is 10:00
    await act(async () => tick(1100));
    expect(mocks.nova.setSchedule).not.toHaveBeenCalled();
    await type("Ready at", "10:45");
    await act(async () => tick(1100));
    expect(mocks.nova.setSchedule).toHaveBeenCalledTimes(1);
    expect(mocks.nova.setSchedule).toHaveBeenCalledWith(expect.objectContaining({ time: "10:45" }));
    // The saved state has not come back yet: the field still shows what was typed.
    expect(input.value).toBe("10:45");

    await type("Ready at", "10:05");
    await act(async () => {
      input.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
      await tick();
    });
    expect(mocks.nova.setSchedule).toHaveBeenLastCalledWith(expect.objectContaining({ time: "10:05" }));
  });

  it("knows which times start at once", () => {
    const now = new Date(2026, 11, 30, 23, 55);
    const base = { enabled: true, mode: "weekly" as const, time: "00:03", date: null, days: [4], leadMinutes: 10, unusedMinutes: 20 };
    expect(startsNow(base, now)).toBe(true); // Thursday, just after midnight
    expect(startsNow({ ...base, days: [3] }, now)).toBe(false);
    expect(startsNow({ ...base, enabled: false }, now)).toBe(false);
    expect(startsNow({ ...base, time: "23:50", days: [3] }, now)).toBe(false);
    expect(startsNow({ ...base, mode: "once", date: "2026-12-31", days: [] }, now)).toBe(true);
  });

  it("does not save a year that is still being typed", async () => {
    await openSchedule();
    await type("Date", "0002-12-31", "0020-12-31");
    await act(async () => tick(1100));
    expect(mocks.nova.setSchedule).not.toHaveBeenCalled();
  });
});
