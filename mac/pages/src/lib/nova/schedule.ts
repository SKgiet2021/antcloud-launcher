import { fmtDate, fmtTime } from "./format";
import type { ScheduleConfig, ScheduleState } from "./types";

export const WEEKDAYS: ReadonlyArray<{ value: number; short: string; long: string }> = [
  { value: 1, short: "Mon", long: "Monday" },
  { value: 2, short: "Tue", long: "Tuesday" },
  { value: 3, short: "Wed", long: "Wednesday" },
  { value: 4, short: "Thu", long: "Thursday" },
  { value: 5, short: "Fri", long: "Friday" },
  { value: 6, short: "Sat", long: "Saturday" },
  { value: 0, short: "Sun", long: "Sunday" },
];

export function scheduleConfig(s: ScheduleState): ScheduleConfig {
  return {
    enabled: s.enabled,
    mode: s.mode,
    time: s.time,
    date: s.date,
    days: [...s.days],
    leadMinutes: s.leadMinutes,
    unusedMinutes: s.unusedMinutes,
  };
}

function localDateValue(d: Date): string {
  return [
    String(d.getFullYear()).padStart(4, "0"),
    String(d.getMonth() + 1).padStart(2, "0"),
    String(d.getDate()).padStart(2, "0"),
  ].join("-");
}

/** The first 8:00 PM (or chosen time) whose start is still ahead. */
export function defaultOnceDate(time: string, leadMinutes: number, now: Date): string {
  const match = /^(\d{1,2}):(\d{2})$/.exec(time);
  if (!match) return localDateValue(now);
  const start = new Date(
    now.getFullYear(),
    now.getMonth(),
    now.getDate(),
    Number(match[1]),
    Number(match[2]),
    0,
    0,
  );
  start.setMinutes(start.getMinutes() - leadMinutes);
  const chosen =
    start.getTime() > now.getTime()
      ? now
      : new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
  return localDateValue(chosen);
}

/** Whether these settings would start the PC as soon as they are saved. */
export function startsNow(c: ScheduleConfig, now: Date): boolean {
  if (!c.enabled) return false;
  const clock = /^(\d{2}):(\d{2})$/.exec(c.time);
  if (!clock) return false;
  // Today, or tomorrow just after midnight.
  return [0, 1].some((ahead) => {
    const ready = new Date(
      now.getFullYear(),
      now.getMonth(),
      now.getDate() + ahead,
      Number(clock[1]),
      Number(clock[2]),
    );
    if (c.mode === "once" ? c.date !== localDateValue(ready) : !c.days.includes(ready.getDay())) {
      return false;
    }
    const left = ready.getTime() - now.getTime();
    return left > 0 && left <= (c.leadMinutes + 1) * 60_000;
  });
}

function sameDay(a: Date, b: Date): boolean {
  return (
    a.getFullYear() === b.getFullYear() &&
    a.getMonth() === b.getMonth() &&
    a.getDate() === b.getDate()
  );
}

/** "Today at 7:50 PM", "Tomorrow at 7:50 PM" or "Wed 30 Dec at 7:50 PM". */
export function formatWhen(iso: string | null | undefined, now: Date): string {
  if (!iso) return "";
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return "";
  if (sameDay(d, now)) return `Today at ${fmtTime(d)}`;
  const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
  if (sameDay(d, tomorrow)) return `Tomorrow at ${fmtTime(d)}`;
  return `${fmtDate(d)} at ${fmtTime(d)}`;
}

/** "Ready at 8:00 PM", "Ready tomorrow at 12:05 AM" or "Ready Wed 30 Dec at 8:00 PM". */
export function formatReady(iso: string | null | undefined, now: Date): string {
  if (!iso) return "";
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return "";
  if (sameDay(d, now)) return `Ready at ${fmtTime(d)}`;
  const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
  if (sameDay(d, tomorrow)) return `Ready tomorrow at ${fmtTime(d)}`;
  return `Ready ${fmtDate(d)} at ${fmtTime(d)}`;
}
