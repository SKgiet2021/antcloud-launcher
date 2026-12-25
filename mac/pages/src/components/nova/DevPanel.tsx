"use client";

import { useState } from "react";
import { useNavigate } from "react-router-dom";
import { nova, useNova } from "@/lib/nova/useNova";
import { ERROR_NOTES, ERROR_ORDER } from "@/lib/nova/errors";
import type { Scenario, SessionState } from "@/lib/nova/types";

const STATES: SessionState[] = [
  "LoggedOut",
  "Idle",
  "Starting",
  "Booting",
  "Ready",
  "Connecting",
  "Streaming",
  "KeepAlive",
  "Cooldown",
  "Error",
];

const SCENARIOS: Scenario[] = ["mid", "low", "fresh", "brief"];

/** Hidden state matrix — every state and error, one click away. */
export function DevPanel() {
  const [open, setOpen] = useState(false);
  const [visible] = useState(() => {
    if (typeof window === "undefined") return true;
    const q = new URLSearchParams(window.location.hash.split("?")[1] ?? "");
    return q.get("dev") !== "0";
  });
  const nav = useNavigate();
  const n = useNova();

  /* Host mode: the machine is real — no state faking, no dev matrix. */
  if (n.mode === "host") return null;

  const jump = (s: SessionState) => {
    nova.setState(s);
    const map: Partial<Record<SessionState, string>> = {
      LoggedOut: "/login",
      Idle: "/",
      Starting: "/launch",
      Booting: "/launch",
      Ready: "/launch",
      Connecting: "/launch",
      Streaming: "/streaming",
      KeepAlive: "/keepalive",
      Cooldown: "/cooldown",
      Error: `/errors/${n.snapshot.error ?? "vmissue"}`,
    };
    nav(map[s] ?? "/");
  };

  return (
    <>
      <button type="button" className="dev-fab" onClick={() => setOpen((o) => !o)}>
        DEV
      </button>
      {open && (
        <div className="dev-panel" role="dialog" aria-label="Developer state panel">
          <p className="dev-h">States</p>
          <div className="dev-grid">
            {STATES.map((s) => (
              <button
                key={s}
                type="button"
                className={`dev-b ${n.snapshot.state === s ? "on" : ""}`}
                onClick={() => jump(s)}
              >
                {s}
              </button>
            ))}
          </div>

          <p className="dev-h">Error injections</p>
          <div className="dev-grid">
            {ERROR_ORDER.map((e) => (
              <button
                key={e}
                type="button"
                className="dev-b"
                title={ERROR_NOTES[e]}
                onClick={() => {
                  nova.injectError(e);
                  nav(`/errors/${e}`);
                }}
              >
                {e}
              </button>
            ))}
            <button type="button" className="dev-b" onClick={() => nova.clearError()}>
              clear
            </button>
          </div>

          <p className="dev-h">Toggles</p>
          <div className="dev-grid">
            <button
              type="button"
              className={`dev-b ${n.flags.fastClock ? "on" : ""}`}
              onClick={() => nova.setFlag({ fastClock: !n.flags.fastClock })}
              title="Clocks run 24×, minutes drain visibly, cooldown flies"
            >
              fast clock {n.flags.fastClock ? "on" : "off"}
            </button>
            <button
              type="button"
              className={`dev-b ${n.flags.nightPlan ? "on" : ""}`}
              onClick={() => nova.setFlag({ nightPlan: !n.flags.nightPlan })}
              title="Night plan: usable 00:30–09:35 only"
            >
              night plan {n.flags.nightPlan ? "on" : "off"}
            </button>
            <button
              type="button"
              className={`dev-b ${n.flags.queueNextBoot ? "on" : ""}`}
              onClick={() => nova.setFlag({ queueNextBoot: !n.flags.queueNextBoot })}
              title="Next start lands in the queue (position 3)"
            >
              queue next boot {n.flags.queueNextBoot ? "on" : "off"}
            </button>
            <button
              type="button"
              className={`dev-b ${n.flags.updateAvailable ? "on" : ""}`}
              onClick={() => nova.setFlag({ updateAvailable: !n.flags.updateAvailable })}
            >
              update {n.client.version} → {n.client.latestVersion}
            </button>
            {(["none", "partial", "full"] as const).map((m) => (
              <button
                key={m}
                type="button"
                className={`dev-b ${n.flags.maintenance === m ? "on" : ""}`}
                onClick={() => nova.setFlag({ maintenance: m })}
              >
                maint {m}
              </button>
            ))}
          </div>

          <p className="dev-h">Plan scenarios</p>
          <div className="dev-grid">
            {SCENARIOS.map((s) => (
              <button
                key={s}
                type="button"
                className={`dev-b ${n.scenario === s ? "on" : ""}`}
                onClick={() => nova.setScenario(s)}
              >
                {s}
              </button>
            ))}
          </div>

          <p className="dev-h">Notes</p>
          <p style={{ margin: 0, color: "var(--ink-3)", lineHeight: 1.6 }}>
            Deep links: <span className="mono">?state=streaming</span>,{" "}
            <span className="mono">?error=serversfull</span>,{" "}
            <span className="mono">?scenario=brief</span>, <span className="mono">?fast=1</span>,{" "}
            <span className="mono">?maintenance=full</span>, <span className="mono">?update=1</span>,{" "}
            <span className="mono">?dev=0</span>. Screenshots: 1440×900 primary, 1280×800 minimum.
          </p>
        </div>
      )}
    </>
  );
}
