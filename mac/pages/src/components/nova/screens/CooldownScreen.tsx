"use client";

import { useState } from "react";
import { useNavigate } from "react-router-dom";
import "../../../styles/screens/flow.css";
import { useNova } from "@/lib/nova/useNova";
import { ScreenShell, Btn, Ring } from "../ui";
import { Odometer } from "../Odometer";
import { goStart, startAgainPending, takeStartAgain } from "@/lib/nova/sessionActions";
import { endedLabel, fmtDur, resetText, justEnded } from "@/lib/nova/format";
import { STOP_NOT_SENT } from "@/lib/nova/failureText";

const COOLDOWN_WINDOW = 90;

/** Cooldown — the host releases your disk; start unlocks when the ring closes. */
export function CooldownScreen() {
  const nav = useNavigate();
  const n = useNova();
  /* The mock counts down locally; the host owns its own clock — when it
     doesn't stream a countdown the screen stays honest (indeterminate ring,
     no invented number). */
  const indeterminate = n.cooldownSecLeft == null && n.snapshot.state !== "Idle";
  const left = Math.ceil(n.cooldownSecLeft ?? 0);
  const unsent = n.snapshot.error === "stopNotSent";
  const done = n.snapshot.state === "Idle";
  // "Start over" on a start that hung. AutoNav goes on once the old PC is gone.
  const [again, setAgain] = useState(startAgainPending);
  // A start that was cancelled leaves no record; the newest one is then about an older session.
  const last = justEnded(n.recent[0], n.now) ? n.recent[0] : null;
  const frac = indeterminate ? 0.42 : Math.max(0, Math.min(1, (n.cooldownSecLeft ?? 0) / COOLDOWN_WINDOW));

  return (
    <ScreenShell footer={false}>
      <div className="boot-wrap">
        <div className="ready-col nova-rise">
          <Ring frac={done ? 1 : frac} size={240} warn={!done}>
            <div>
              <div className="ready-count" style={{ color: done ? "var(--mint)" : "var(--amber)" }}>
                {done ? "0" : indeterminate ? "—" : <Odometer value={left} />}
              </div>
              <p className="lab" style={{ marginTop: 10 }}>
                {done
                  ? "ready to start again"
                  : indeterminate
                    ? "waiting for Antcloud"
                    : left === 1
                      ? "second at most"
                      : "seconds at most"}
              </p>
            </div>
          </Ring>

          <h1 className="flow-title" style={{ marginTop: 32 }}>
            {done ? "Your PC is off" : unsent ? "Your PC may still be on" : "Your PC is shutting down"}
          </h1>
          <p className="cool-note">
            {unsent && !done ? STOP_NOT_SENT : again
              ? "Antcloud takes the PC that got stuck back first. Then a new start begins by itself."
              : "It saves your disk first. This takes about 90 seconds, then you can start it again."}
          </p>

          <div className="ready-actions">
            <Btn
              variant="primary"
              className="btn-lg"
              disabled={!done}
              onClick={() => goStart(nav)}
            >
              Start PC
            </Btn>
            {again && !done && (
              <Btn
                variant="quiet"
                className="btn-lg"
                onClick={() => {
                  takeStartAgain();
                  setAgain(false);
                }}
              >
                Don&apos;t start again
              </Btn>
            )}
          </div>

          {last && (
            <div className="receipt" aria-label="Your last session">
              <div className="receipt-row">
                <span className="lab">Plan time used</span>
                <b className="mono receipt-total">{fmtDur(last.minutes)}</b>
              </div>
              {last.held > 0 && (
                <div className="receipt-row">
                  <span className="lab">Kept on while you were away</span>
                  <b className="mono">{fmtDur(last.held)}</b>
                </div>
              )}
              <div className="receipt-row">
                <span className="lab">How it ended</span>
                <b>{endedLabel(last)}</b>
              </div>
            </div>
          )}

          {n.snapshot.error === "planover" ? (
            <p className="flow-warnline">
              Your plan time has run out.{resetText(n.resetAt, " It resets ", ".")}
            </p>
          ) : (
            <p className="lab" style={{ marginTop: 18 }}>
              {resetText(n.resetAt)}
            </p>
          )}
        </div>
      </div>
    </ScreenShell>
  );
}
