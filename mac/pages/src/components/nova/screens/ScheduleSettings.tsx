"use client";

import { useEffect, useRef, useState, type ReactNode } from "react";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import type { ScheduleConfig } from "@/lib/nova/types";
import { defaultSchedule } from "@/lib/nova/assemble";
import {
  WEEKDAYS,
  defaultOnceDate,
  formatReady,
  formatWhen,
  scheduleConfig,
  startsNow,
} from "@/lib/nova/schedule";
import { Seg, Toggle } from "../ui";

const LEAD_OPTIONS = [5, 10, 15, 20, 30];
const UNUSED_OPTIONS = [10, 15, 20, 30, 45, 60];

function withCurrent(values: number[], current: number): number[] {
  return values.includes(current) ? values : [...values, current].sort((a, b) => a - b);
}

function Row({
  title,
  note,
  below,
  value,
  children,
}: {
  title: string;
  note?: string;
  below?: ReactNode;
  value?: ReactNode;
  children?: ReactNode;
}) {
  return (
    <div className="set-row">
      <div className="set-row-txt">
        <b>{title}</b>
        {note && <span>{note}</span>}
        {below}
      </div>
      {value != null ? <span className="set-val">{value}</span> : children}
    </div>
  );
}

/** Long enough to type the next digit, short enough to feel saved at once. */
const TYPING_PAUSE_MS = 900;
/** For a value that would start the PC at once: it may be half of the one that is meant. */
const CAREFUL_PAUSE_MS = 5000;

/**
 * A time or date field. Each typed digit already makes a valid value, so it is saved only
 * after a pause, on Return, or when the field is left. While the cursor is in it, the field
 * keeps what was typed: writing into it would throw the cursor back to the start.
 */
function TypedField({
  type,
  label,
  value,
  valid,
  disabled,
  careful,
  onCommit,
}: {
  type: "time" | "date";
  label: string;
  value: string;
  valid: RegExp;
  disabled: boolean;
  careful: (value: string) => boolean;
  onCommit: (value: string) => Promise<void>;
}) {
  const inside = useRef(false);
  const [draft, setDraft] = useState<string | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  useEffect(() => () => clearTimeout(timer.current), []);

  const commit = async (next: string | null) => {
    clearTimeout(timer.current);
    if (next === null) return;
    if (next !== value && valid.test(next)) await onCommit(next);
    // What was typed during the save stays.
    setDraft((now) => (now === next && !inside.current ? null : now));
  };

  return (
    <input
      type={type}
      className="sched-input"
      aria-label={label}
      value={draft ?? value}
      disabled={disabled}
      onChange={(e) => {
        const next = e.target.value;
        setDraft(next);
        clearTimeout(timer.current);
        if (!valid.test(next)) return;
        const pause = careful(next) ? CAREFUL_PAUSE_MS : TYPING_PAUSE_MS;
        timer.current = setTimeout(() => void commit(next), pause);
      }}
      onFocus={() => {
        inside.current = true;
      }}
      onBlur={() => {
        inside.current = false;
        void commit(draft);
      }}
      onKeyDown={(e) => {
        if (e.key === "Enter") void commit(draft);
      }}
    />
  );
}

/** Settings → Ready at a time. Off by default; the engine starts nothing in the demo. */
export function ScheduleSettings() {
  const n = useNova();
  const schedule = n.schedule ?? defaultSchedule();
  const now = n.now;
  const locked = n.demo;
  const [saving, setSaving] = useState(false);

  // What is on its way to the engine. A change made meanwhile joins it and is sent next, so
  // the controls never lock and no click is lost.
  const wanted = useRef<ScheduleConfig | null>(null);
  const current = () => wanted.current ?? scheduleConfig(schedule);

  const update = async (patch: Partial<ScheduleConfig>) => {
    if (locked) return;
    const running = wanted.current !== null;
    wanted.current = { ...current(), ...patch };
    if (running) return;
    setSaving(true);
    let saved = false;
    try {
      let sent: ScheduleConfig;
      do {
        sent = wanted.current;
        await nova.setSchedule(sent);
        saved = true;
      } while (wanted.current !== sent);
    } catch {
      toast.error(
        "Schedule not saved",
        saved ? "Your last change was not saved. Try again." : "Nothing was changed. Try again.",
      );
    } finally {
      wanted.current = null;
      setSaving(false);
    }
  };

  const toggle = (enabled: boolean) => {
    const config = current();
    const fallback = defaultOnceDate(config.time, config.leadMinutes, now);
    const date =
      config.mode === "once"
        ? enabled
          ? config.date && config.date >= fallback
            ? config.date
            : fallback
          : config.date
        : null;
    void update({ enabled, date });
  };

  const nextText = (() => {
    if (schedule.mode === "weekly" && schedule.days.length === 0) {
      return "Pick at least one day.";
    }
    if (!schedule.nextStartAt) return "No more starts.";
    return formatWhen(schedule.nextStartAt, now);
  })();

  return (
    <>
      <h1 className="set-h">Ready at a time</h1>
      <p className="set-sub">
        Start your cloud PC before the time you pick, so it is ready to play. This uses plan
        time.
      </p>

      <div className="set-group">
        <Row title="Start my PC at a set time">
          <Toggle
            checked={schedule.enabled}
            onChange={(value) => void toggle(value)}
            label="Start my PC at a set time"
            disabled={locked}
          />
        </Row>
      </div>

      <div className="set-group sched-form" data-disabled={locked || undefined} aria-busy={saving || undefined}>
        <Row title="Ready at">
          <TypedField
            type="time"
            label="Ready at"
            value={schedule.time}
            valid={/^\d{2}:\d{2}$/}
            disabled={locked}
            careful={(time) => startsNow({ ...current(), time }, now)}
            onCommit={(time) => update({ time })}
          />
        </Row>

        <Row title="Repeat">
          <Seg
            options={["Once", "Days of the week"] as const}
            value={schedule.mode === "weekly" ? "Days of the week" : "Once"}
            ariaLabel="Repeat"
            disabled={locked}
            onChange={(choice) => {
              if (choice === "Once") {
                void update({
                  mode: "once",
                  date:
                    schedule.date ??
                    defaultOnceDate(schedule.time, schedule.leadMinutes, now),
                  days: [],
                });
              } else {
                void update({ mode: "weekly", date: null, days: [...schedule.days] });
              }
            }}
          />
        </Row>

        {schedule.mode === "once" ? (
          <Row title="Date">
            <TypedField
              type="date"
              label="Date"
              value={schedule.date ?? ""}
              valid={/^20\d{2}-\d{2}-\d{2}$/}
              disabled={locked}
              careful={(date) => startsNow({ ...current(), date }, now)}
              onCommit={(date) => update({ date })}
            />
          </Row>
        ) : (
          <div className="set-row sched-days-row">
            <div className="set-row-txt">
              <b id="sched-days-label">Days</b>
              {schedule.days.length === 0 && <span>Pick at least one day.</span>}
            </div>
            <div className="sched-days" role="group" aria-labelledby="sched-days-label">
              {WEEKDAYS.map((day) => {
                const pressed = schedule.days.includes(day.value);
                return (
                  <button
                    key={day.value}
                    type="button"
                    className="sched-day"
                    aria-pressed={pressed}
                    aria-label={day.long}
                    data-on={pressed || undefined}
                    disabled={locked}
                    onClick={() => {
                      const chosen = current().days;
                      const days = chosen.includes(day.value)
                        ? chosen.filter((d) => d !== day.value)
                        : [...chosen, day.value].sort((a, b) => a - b);
                      void update({ days });
                    }}
                  >
                    {day.short}
                  </button>
                );
              })}
            </div>
          </div>
        )}

        <Row
          title="Start before"
          note="A start usually takes a minute or two, sometimes longer, and it may wait in line."
        >
          <select
            className="sched-input"
            aria-label="Start before"
            value={String(schedule.leadMinutes)}
            disabled={locked}
            onChange={(e) => void update({ leadMinutes: Number(e.target.value) })}
          >
            {withCurrent(LEAD_OPTIONS, schedule.leadMinutes).map((minutes) => (
              <option key={minutes} value={minutes}>
                {minutes} minutes
              </option>
            ))}
          </select>
        </Row>

        <Row
          title="Turn off if unused after"
          note="If you have not connected by then, your PC turns off. Antcloud tells you 5 minutes before."
        >
          <select
            className="sched-input"
            aria-label="Turn off if unused after"
            value={String(schedule.unusedMinutes)}
            disabled={locked}
            onChange={(e) => void update({ unusedMinutes: Number(e.target.value) })}
          >
            {withCurrent(UNUSED_OPTIONS, schedule.unusedMinutes).map((minutes) => (
              <option key={minutes} value={minutes}>
                {minutes} minutes
              </option>
            ))}
          </select>
        </Row>
      </div>

      {schedule.enabled && (
        <div className="set-group">
          <Row
            title="Next start"
            value={nextText}
            below={
              schedule.nextStartAt && schedule.nextReadyAt ? (
                <span>{formatReady(schedule.nextReadyAt, now)}</span>
              ) : undefined
            }
          />
        </div>
      )}

      <p className="set-sub">
        Antcloud must be open and your Mac awake at that time. Closing the Antcloud window is
        fine; quitting it is not. Antcloud cannot wake your Mac or open itself.
      </p>
      <p className="set-sub">
        It won’t start while a session is running, when a sign-in is needed, or when fewer
        than 30 minutes are left. If it misses the time, it starts only up to 15 minutes after
        the ready time.
      </p>
      {locked && <p className="set-sub">The demo can’t start your PC at a time.</p>}
    </>
  );
}
