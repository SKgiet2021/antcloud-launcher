"use client";

import { useEffect, useRef, useState } from "react";
import { whileShown } from "@/lib/nova/onScreen";
import styles from "./HoldTimer.module.css";

const CHOICES = [
  { minutes: 0, label: "Off" },
  { minutes: 15, label: "15 min" },
  { minutes: 30, label: "30 min" },
  { minutes: 60, label: "1 hour" },
  { minutes: 120, label: "2 hours" },
] as const;
const GET_METHOD = "holdTimer.get";
const SET_METHOD = "holdTimer.set";

type HoldTimerResponse = { stopAt?: string | null };
type HoldTimerBridge = {
  invoke<T = unknown>(method: string, payload?: unknown): Promise<T>;
};

function getHoldTimerBridge(): HoldTimerBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  if (!candidate || typeof candidate !== "object") return null;
  const invoke = (candidate as { invoke?: unknown }).invoke;
  if (typeof invoke !== "function") return null;
  return candidate as HoldTimerBridge;
}

function readStopAt(response: unknown): string | null {
  if (response == null) return null;
  const raw = (response as HoldTimerResponse).stopAt;
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== "string" || !Number.isFinite(Date.parse(raw))) {
    throw new Error("holdTimerResponse");
  }
  return raw;
}

function formatRemaining(remainingMs: number): string {
  const totalSeconds = Math.max(0, Math.ceil(remainingMs / 1000));
  const hours = Math.floor(totalSeconds / 3600);
  const minutes = Math.floor((totalSeconds % 3600) / 60);
  const seconds = totalSeconds % 60;
  if (hours > 0) {
    return `${hours}h ${String(minutes).padStart(2, "0")}m ${String(seconds).padStart(2, "0")}s`;
  }
  if (minutes > 0) {
    return `${minutes}m ${String(seconds).padStart(2, "0")}s`;
  }
  return `${seconds}s`;
}

/** Turns the kept-on PC off after a while. The app's host owns the clock; this only shows and sets it. */
export function HoldTimer() {
  const [bridge] = useState<HoldTimerBridge | null>(getHoldTimerBridge);
  const [supported, setSupported] = useState<boolean | null>(null);
  /** undefined while the real timer is unknown, so nothing claims to be "Off". */
  const [stopAt, setStopAt] = useState<string | null | undefined>(undefined);
  const [chosen, setChosen] = useState<number | null>(null);
  const [busy, setBusy] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  const [error, setError] = useState("");
  const mountedRef = useRef(true);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  useEffect(() => {
    if (!bridge) return;
    let alive = true;

    void bridge
      .invoke<HoldTimerResponse>(GET_METHOD)
      .then((response) => {
        if (!alive) return;
        setSupported(true);
        try {
          setStopAt(readStopAt(response));
          setNow(Date.now());
        } catch {
          setError("Couldn’t read the timer. Pick a time to set it again.");
        }
      })
      .catch(() => {
        if (alive) setSupported(false);
      });

    return () => {
      alive = false;
    };
  }, [bridge]);

  useEffect(() => {
    if (!stopAt) return;
    const stopMs = Date.parse(stopAt);
    if (stopMs <= Date.now()) return;

    const stop = whileShown(() => {
      const current = Date.now();
      setNow(current);
      if (current >= stopMs) stop();
    }, 1000);

    return stop;
  }, [stopAt]);

  if (!supported || !bridge) return null;

  const remainingMs = stopAt ? Math.max(0, Date.parse(stopAt) - now) : 0;
  const status = !stopAt
    ? null
    : remainingMs > 0
      ? `Turns off in ${formatRemaining(remainingMs)}`
      : "Turning off now";

  const choose = async (minutes: number) => {
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      const next = readStopAt(await bridge.invoke<HoldTimerResponse>(SET_METHOD, { minutes }));
      if ((next !== null) !== minutes > 0) throw new Error("holdTimerNotConfirmed");
      if (!mountedRef.current) return;
      setStopAt(next);
      setChosen(minutes);
      setNow(Date.now());
    } catch {
      // What is set now is no longer certain: ask instead of assuming.
      const actual = await bridge
        .invoke<HoldTimerResponse>(GET_METHOD)
        .then(readStopAt)
        .catch(() => undefined);
      if (!mountedRef.current) return;
      setStopAt(actual);
      setChosen(null);
      setNow(Date.now());
      setError(minutes > 0 ? "Couldn’t set the timer. Try again." : "Couldn’t turn the timer off. Try again.");
    } finally {
      if (mountedRef.current) setBusy(false);
    }
  };

  return (
    <section className={styles.timer} aria-label="Turn off by itself">
      <div className={styles.controls}>
        <span className={styles.title}>Turn off by itself</span>
        <div className={styles.choices} role="group" aria-label="Turn off after">
          {CHOICES.map((c) => (
            <button
              key={c.minutes}
              type="button"
              className={styles.choice}
              aria-pressed={c.minutes === 0 ? stopAt === null : Boolean(stopAt) && chosen === c.minutes}
              disabled={busy}
              onClick={() => void choose(c.minutes)}
            >
              {c.label}
            </button>
          ))}
        </div>
        {status && (
          <span className={styles.countdown} role="timer">
            {status}
          </span>
        )}
      </div>
      {error ? (
        <p className={styles.error} role="alert">
          {error}
        </p>
      ) : (
        stopAt && (
          <p className={styles.note}>Save your work on it before then. Connecting cancels this.</p>
        )
      )}
    </section>
  );
}
