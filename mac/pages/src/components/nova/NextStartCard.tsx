"use client";

import { useState } from "react";
import { failureText } from "@/lib/nova/failureText";
import { formatReady, formatWhen } from "@/lib/nova/schedule";
import * as novaStore from "@/lib/nova/useNova";

/** The next scheduled start, at the left of Home's footer, with one-time Skip. */
export function NextStartCard() {
  const n = novaStore.useNova();
  const schedule = n.schedule;
  const [busy, setBusy] = useState(false);

  if (!schedule || !schedule.enabled) return null;
  const nextStartAt = schedule.nextStartAt;
  const nextReadyAt = schedule.nextReadyAt;
  if (!nextStartAt || !nextReadyAt) return null;
  const start = new Date(nextStartAt);
  const ready = new Date(nextReadyAt);
  if (!Number.isFinite(start.getTime()) || !Number.isFinite(ready.getTime())) return null;
  if (start.getTime() <= n.now.getTime()) return null;

  const startText = formatWhen(nextStartAt, n.now);
  const readyText = formatReady(nextReadyAt, n.now);
  const occurrence = nextReadyAt;

  const undo = async (readyAt: string) => {
    try {
      const state = await novaStore.nova.skipNextStart(readyAt, true);
      const next = formatWhen(state.nextStartAt, new Date());
      novaStore.toast.ok("Start put back", next ? `Next start is ${next}.` : "No more starts are set.");
    } catch (error) {
      const stale = error instanceof Error && error.message === "scheduleStale";
      novaStore.toast.error(
        "Could not undo the skip",
        stale ? "This start has already passed." : failureText(error),
      );
    }
  };

  const skip = async () => {
    if (busy) return;
    setBusy(true);
    try {
      const state = await novaStore.nova.skipNextStart(occurrence);
      const next = formatWhen(state.nextStartAt, new Date());
      novaStore.pushToast({
        kind: "ok",
        title: "Skipped this start",
        body: next ? `Next start is ${next}.` : "No more starts are set.",
        action: { label: "Undo", run: () => void undo(occurrence) },
      });
    } catch (error) {
      const stale = error instanceof Error && error.message === "scheduleStale";
      novaStore.toast.error(
        "Could not skip this start",
        stale ? "It has already begun or passed." : failureText(error),
      );
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="fg-schedule" aria-label="Next scheduled start">
      <div className="fg-schedule-copy">
        <span className="fg-schedule-label">Next start</span>
        <span className="fg-schedule-when">{startText}</span>
        <span className="fg-schedule-ready">{readyText}</span>
      </div>
      <button
        type="button"
        className="btn btn-ghost btn-sm fg-schedule-skip"
        aria-label={`Skip the start on ${startText}`}
        aria-busy={busy || undefined}
        disabled={busy}
        onClick={() => void skip()}
      >
        {busy ? "Skipping…" : "Skip once"}
      </button>
    </section>
  );
}
