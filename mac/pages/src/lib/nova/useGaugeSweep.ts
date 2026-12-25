"use client";

import { useEffect, useRef, useState } from "react";

/* ————————————————————————————————————————————————————————————————————————————
   Fuel-gauge startup sweep.

   A real fuel gauge doesn't appear at its reading: the needle rises and the
   mechanical odometer rolls up to it. This hook produces the same effect once
   per home mount — 0 → the plan's remaining minutes — then switches to short,
   quiet updates so live minute ticks don't replay the whole intro.
   ———————————————————————————————————————————————————————————————————————————— */

const INTRO_MS = 3600;
const UPDATE_MS = 700;
const LANDING_AT = 0.72;
const LANDING_FROM = 0.999;

function easeOutCubic(t: number): number {
  return 1 - Math.pow(1 - t, 3);
}

/**
 * Fast sweep to 99.9%, then a full second for the last 0.1% (about nine
 * minutes on a 9,000-minute plan). The units wheel visibly crawls to rest
 * instead of snapping through the final values.
 */
function sweepEase(t: number): number {
  if (t < LANDING_AT) {
    return LANDING_FROM * easeOutCubic(t / LANDING_AT);
  }
  const u = (t - LANDING_AT) / (1 - LANDING_AT);
  return LANDING_FROM + (1 - LANDING_FROM) * (1 - Math.pow(1 - u, 2));
}

export function useGaugeSweep(target: number, introMs = INTRO_MS): { value: number; sweeping: boolean } {
  const safeTarget = Number.isFinite(target) ? Math.max(0, target) : 0;
  const [value, setValue] = useState(0);
  const [sweeping, setSweeping] = useState(safeTarget > 0);
  const current = useRef(0);
  const introDone = useRef(false);

  useEffect(() => {
    const to = safeTarget;
    const from = current.current;

    const reduced =
      typeof window !== "undefined" &&
      (window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false);

    if (reduced || Math.abs(to - from) < 0.5) {
      current.current = to;
      if (to > 0) introDone.current = true;
      const raf = requestAnimationFrame(() => {
        setValue(to);
        setSweeping(false);
      });
      return () => cancelAnimationFrame(raf);
    }

    const intro = !introDone.current;
    const duration = intro ? introMs : UPDATE_MS;

    let raf = 0;
    let start: number | null = null;
    let lastPaint = 0;
    let announced = !intro;

    const step = (now: number) => {
      if (!announced) {
        announced = true;
        setSweeping(true);
      }
      if (start == null) start = now;
      const t = Math.min(1, (now - start) / duration);
      const next = from + (to - from) * sweepEase(t);

      // ~30 fps is enough for the wheels; 60 fps just re-renders every digit.
      if (now - lastPaint >= 30 || t >= 1) {
        lastPaint = now;
        current.current = next;
        setValue(next);
      }

      if (t < 1) {
        raf = requestAnimationFrame(step);
      } else {
        current.current = to;
        setValue(to);
        introDone.current = true;
        setSweeping(false);
      }
    };

    raf = requestAnimationFrame(step);
    return () => cancelAnimationFrame(raf);
  }, [safeTarget, introMs]);

  return { value, sweeping };
}
