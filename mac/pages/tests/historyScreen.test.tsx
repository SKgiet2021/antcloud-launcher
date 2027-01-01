import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const h = vi.hoisted(() => ({ state: {} as Record<string, any> }));

vi.mock("@/lib/nova/useNova", () => ({
  nova: { setSettings: vi.fn() },
  useNova: () => h.state,
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
}));
vi.mock("@/components/nova/Vega", () => ({ Vega: () => null, VEGA_EVENT: "nova-vega" }));

import { buildDays, HistoryScreen } from "@/components/nova/screens/HistoryScreen";
import type { EndReason, SessionRecord } from "@/lib/nova/types";

const record = (start: Date, minutes: number, held: number, over: Partial<SessionRecord> = {}): SessionRecord => ({
  id: `${start.getTime()}-${over.ended ?? "you"}`,
  start,
  minutes,
  held,
  ended: "you",
  kind: "stream",
  ...over,
});

const NOW = new Date(2026, 11, 24, 12, 0, 0);

const day = (days: ReturnType<typeof buildDays>, d: number) => {
  const found = days.find((b) => b.date.getFullYear() === 2026 && b.date.getMonth() === 11 && b.date.getDate() === d);
  if (!found) throw new Error(`no bucket for Dec ${d}`);
  return found;
};

describe("buildDays", () => {
  it("splits a session at midnight: 23:30 to 01:30", () => {
    const days = buildDays([record(new Date(2026, 11, 22, 23, 30), 120, 0)], NOW);
    expect(day(days, 22).minutes).toBe(30);
    expect(day(days, 23).minutes).toBe(90);
    expect(day(days, 23).held).toBe(0);
    expect(days.reduce((s, b) => s + b.minutes, 0)).toBe(120);
  });

  it("spreads old held totals in proportion to each day's minutes", () => {
    const days = buildDays([record(new Date(2026, 11, 22, 23, 30), 90, 30)], NOW);
    expect(day(days, 22)).toMatchObject({ minutes: 30, held: 10 });
    expect(day(days, 23)).toMatchObject({ minutes: 60, held: 20 });
  });

  it("counts time held before reconnecting on the day it happened", () => {
    const start = new Date(2026, 11, 22, 23, 30);
    const days = buildDays([record(start, 90, 30, {
      heldSpans: [{ start: start.toISOString(), end: new Date(2026, 11, 23).toISOString() }],
    })], NOW);
    expect(day(days, 22)).toMatchObject({ minutes: 30, held: 30 });
    expect(day(days, 23)).toMatchObject({ minutes: 60, held: 0 });
  });

  it("splits a recorded hold over midnight", () => {
    const days = buildDays([record(new Date(2026, 11, 22, 23, 0), 180, 150, {
      heldSpans: [{
        start: new Date(2026, 11, 22, 23, 30).toISOString(),
        end: new Date(2026, 11, 23, 2).toISOString(),
      }],
    })], NOW);
    expect(day(days, 22)).toMatchObject({ minutes: 60, held: 30 });
    expect(day(days, 23)).toMatchObject({ minutes: 120, held: 120 });
    expect(days.reduce((s, b) => s + b.minutes, 0)).toBe(180);
    expect(days.reduce((s, b) => s + b.held, 0)).toBe(150);
  });

  it("never counts more held than the session lasted", () => {
    const days = buildDays([record(new Date(2026, 11, 23, 10, 0), 30, 500)], NOW);
    expect(day(days, 23)).toMatchObject({ minutes: 30, held: 30 });
  });

  it("counts only the part inside the 14 days when a session began before them", () => {
    // First day is Dec 11; session runs Dec 10 23:00 to Dec 11 02:00.
    const days = buildDays([record(new Date(2026, 11, 10, 23, 0), 180, 0)], NOW);
    expect(day(days, 11).minutes).toBe(120);
    expect(days).toHaveLength(14);
    expect(days[0].date.getDate()).toBe(11);
    expect(days.reduce((s, b) => s + b.minutes, 0)).toBe(120);
  });

  it("keeps a plain same-day session exact", () => {
    const days = buildDays([record(new Date(2026, 11, 23, 10, 0), 45, 10)], NOW);
    expect(day(days, 23)).toMatchObject({ minutes: 45, held: 10 });
    expect(days.reduce((s, b) => s + b.minutes, 0)).toBe(45);
  });

  it("gives nothing after now its own day", () => {
    // 11:00 plus 120 minutes reaches 13:00, but now is 12:00.
    const days = buildDays([record(new Date(2026, 11, 24, 11, 0), 120, 0)], NOW);
    expect(day(days, 24).minutes).toBe(60);
    expect(days.reduce((s, b) => s + b.minutes, 0)).toBe(60);

    const future = buildDays([record(new Date(2026, 11, 24, 13, 0), 30, 0)], NOW);
    expect(future.reduce((s, b) => s + b.minutes, 0)).toBe(0);
  });
});

describe("history filter: Streamed only", () => {
  let root: Root | null = null;
  let container: HTMLDivElement | null = null;

  beforeEach(() => {
    container = document.createElement("div");
    document.body.appendChild(container);
  });
  afterEach(() => {
    act(() => root?.unmount());
    container?.remove();
    root = null;
    container = null;
  });

  it("shows sessions with nothing kept on, whatever ended them, except kept", async () => {
    const all: EndReason[] = ["you", "idle", "kept", "plan", "error", "reset", "lost"];
    const rows: SessionRecord[] = [
      ...all.map((ended, i) =>
        record(new Date(2026, 11, 23, 8 + i, 0), 20, 0, { ended, id: `plain-${ended}` }),
      ),
      record(new Date(2026, 11, 23, 20, 0), 30, 10, { ended: "you", id: "held-you" }),
      record(new Date(2026, 11, 23, 21, 0), 30, 10, { ended: "kept", id: "held-kept" }),
    ];
    h.state = {
      now: NOW,
      resetAt: new Date(2026, 11, 30, 9, 0),
      snapshot: { state: "Idle", keepAliveEnabled: false, reconnectOffered: false },
      plan: { planName: "Pro", isPaid: true, leftMinutes: 120, totalMinutes: 120, usedMinutes: 0 },
      totalMinutes: 120,
      remaining: 120,
      reserveMinutes: 12,
      projection: { kind: "none" },
      settings: {},
      machine: { name: "Host A", region: "India", rttMs: 20, ip: "10.0.0.2", spec: "8 vCPU" },
      caps: { h264: true, hevc: true, av1: true, hdr: true, yuv444: false, maxFps: 120, maxWidth: 2560 },
      capsKnown: true,
      flags: { nightPlan: false, maintenance: "none" },
      night: { isOpen: true, nextOpen: null },
      client: { version: "1.0.0" },
      launcherVersion: "1.0.0",
      recent: rows,
      archive: [],
    };
    root = createRoot(container!);
    await act(async () => {
      root!.render(
        <MemoryRouter>
          <HistoryScreen />
        </MemoryRouter>,
      );
    });
    const tab = [...container!.querySelectorAll("button")].find((b) => b.textContent?.trim() === "Streamed only");
    expect(tab).toBeTruthy();
    await act(async () => {
      tab!.click();
    });
    const shown = [...container!.querySelectorAll(".hist-tbl tbody tr")].map((tr) => tr.textContent ?? "");
    expect(shown).toHaveLength(6);
    // The six plain sessions stay; "kept" and any session with held minutes leave.
    const labels = shown.map((t) => t);
    expect(labels.some((t) => t.includes("Ended with an error"))).toBe(true);
    expect(labels.some((t) => t.includes("Out of minutes"))).toBe(true);
    expect(labels.some((t) => t.includes("Server reset the session"))).toBe(true);
    expect(labels.some((t) => t.includes("Connection lost"))).toBe(true);
    expect(labels.some((t) => t.includes("Idle shutdown"))).toBe(true);
    expect(labels.some((t) => t.includes("Kept on"))).toBe(false);
    expect(labels.filter((t) => t.includes("Stopped by you"))).toHaveLength(1);
  });
});
