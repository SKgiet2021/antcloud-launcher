"use client";

import { useRef, useState } from "react";
import { fmtDur, fmtInt } from "@/lib/nova/format";

/*
 * Rolling figures. Each digit that changes rolls one step (counting down, the new
 * digit enters from above), so 1,280 → 1,279 moves two wheels by one, like a
 * mechanical counter. Plex Mono is fixed width, so nothing reflows.
 * Ported 1:1 from the selected design.
 */

export function Odometer({
  value,
  className,
  format = fmtInt,
}: {
  value: number;
  className?: string;
  format?: (n: number) => string;
}) {
  const text = format(value);
  const prev = useRef(value);
  const dir = useRef<"down" | "up">("down");
  if (prev.current !== value) {
    dir.current = value < prev.current ? "down" : "up";
    prev.current = value;
  }
  const chars = text.split("");
  return (
    <span className={`odo ${className ?? ""}`}>
      <span className="sr-only">{text}</span>
      <span aria-hidden="true" className="odo-row">
        {chars.map((ch, i) => {
          // Key by position from the right, so the units wheel stays the units wheel.
          const key = chars.length - i;
          return /\d/.test(ch) ? (
            <Digit key={key} digit={ch} dir={dir.current} />
          ) : (
            <span key={`sep-${key}`} className="odo-sep">
              {ch}
            </span>
          );
        })}
      </span>
    </span>
  );
}

const WHEEL = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"];

/**
 * True odometer carry: a wheel only starts moving toward the next digit as the
 * wheels below it roll through 9. At 8,760 the thousands wheel is exactly 8,
 * not 8.76 (which would visually read 9). p=0 is the units wheel and turns
 * continuously with the fractional value.
 */
export function wheelPhase(value: number, p: number): number {
  const v = Math.max(0, value);
  const place = Math.pow(10, p);
  const digits = Math.floor(v / place) % 10;
  if (p === 0) return digits + (v - Math.floor(v));
  const lower = v % place;
  const step = place / 10;
  const carry = Math.min(1, Math.max(0, (lower - (place - step)) / step));
  return digits + carry;
}

/**
 * Continuous mechanical wheel used only for the home gauge's startup sweep.
 * Every position rolls from its zero to the target reading; the tens wheel
 * turns a tenth as fast as the units wheel, like a real odometer. The target
 * supplies grouping/width so the layout doesn't jump while counting.
 */
export function SweepOdometer({
  value,
  target,
  className,
  minDigits = 1,
}: {
  value: number;
  target: number;
  className?: string;
  minDigits?: number;
}) {
  const safeTarget = Math.max(0, Math.floor(target));
  const template = fmtInt(safeTarget).padStart(minDigits, "0");
  const digitCount = template.replace(/\D/g, "").length;
  let power = digitCount - 1;

  return (
    <span className={`odo ${className ?? ""}`}>
      <span className="sr-only">{template}</span>
      <span aria-hidden="true" className="odo-row">
        {[...template].map((ch, i) => {
          if (!/\d/.test(ch)) {
            return (
              <span key={`sep-${i}`} className="odo-sep">
                {ch}
              </span>
            );
          }
          const p = power--;
          return <Wheel key={`wheel-${p}`} phase={wheelPhase(value, p)} />;
        })}
      </span>
    </span>
  );
}

const twoDigits = (n: number) => String(n).padStart(2, "0");

/** Plan time as rolling hours and minutes: 7,103 → 118h 23m. Under an hour only minutes show. */
export function TimeOdometer({ minutes, className }: { minutes: number; className?: string }) {
  const total = Math.max(0, Math.round(minutes));
  const hours = Math.floor(total / 60);
  return (
    <span className={`odo-time ${className ?? ""}`}>
      <span className="sr-only">{fmtDur(total)}</span>
      <span aria-hidden="true">
        {hours > 0 && (
          <>
            <Odometer value={hours} />
            <span className="odo-unit">h</span>
          </>
        )}
        <Odometer value={total % 60} format={hours > 0 ? twoDigits : fmtInt} />
        <span className="odo-unit">m</span>
      </span>
    </span>
  );
}

/** The same figure while the home gauge fills up. */
export function SweepTime({ value, target, className }: { value: number; target: number; className?: string }) {
  const goal = Math.max(0, Math.floor(target));
  const goalHours = Math.floor(goal / 60);
  const now = Math.min(goal, Math.max(0, value));
  const minutes = now % 60;
  // The hour wheel turns only while the last minute of the hour rolls over.
  const hours = Math.floor(now / 60) + Math.max(0, minutes - 59);
  return (
    <span className={`odo-time ${className ?? ""}`} aria-hidden="true">
      {goalHours > 0 && (
        <>
          <SweepOdometer value={hours} target={goalHours} />
          <span className="odo-unit">h</span>
        </>
      )}
      <SweepOdometer value={minutes} target={goal % 60} minDigits={goalHours > 0 ? 2 : 1} />
      <span className="odo-unit">m</span>
    </span>
  );
}

function Wheel({ phase }: { phase: number }) {
  return (
    <span className="odo-digit">
      <span className="odo-measure">0</span>
      <span className="odo-wheel" style={{ transform: `translateY(${(-phase).toFixed(4)}em)` }}>
        {WHEEL.map((d, i) => (
          <span key={i} className="odo-cell">
            {d}
          </span>
        ))}
      </span>
    </span>
  );
}

function Digit({ digit, dir }: { digit: string; dir: "down" | "up" }) {
  const [state, setState] = useState({ curr: digit, prev: "", turn: 0, dir });
  if (state.curr !== digit) {
    setState({ curr: digit, prev: state.curr, turn: state.turn + 1, dir });
  }
  return (
    <span className="odo-digit">
      <span className="odo-measure">0</span>
      {state.turn > 0 && (
        <span key={`o${state.turn}`} className={`odo-face odo-out odo-${state.dir}`}>
          {state.prev}
        </span>
      )}
      <span key={`i${state.turn}`} className={`odo-face ${state.turn > 0 ? `odo-in odo-${state.dir}` : ""}`}>
        {state.curr}
      </span>
    </span>
  );
}
