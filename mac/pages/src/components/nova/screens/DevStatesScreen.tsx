"use client";

import { useNavigate } from "react-router-dom";
import "../../../styles/screens/dev-states.css";
import { nova, useNova } from "@/lib/nova/useNova";
import { ScreenShell, Btn, Dot } from "../ui";
import { ERROR_NOTES, ERROR_ORDER } from "@/lib/nova/errors";
import type { ErrorReason, Scenario, SessionState } from "@/lib/nova/types";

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

interface Shot {
  route: string;
  note: string;
}

const SHOT_GROUPS: Array<{ group: string; shots: Shot[] }> = [
  {
    group: "Dashboard · Login",
    shots: [
      { route: "/?dev=0", note: "home · the reference frame" },
      { route: "/login?dev=0", note: "sign-in" },
    ],
  },
  {
    group: "Launch",
    shots: [
      { route: "/launch?dev=0", note: "preflight + ignition" },
      { route: "/stream-settings?dev=0", note: "stream settings" },
      { route: "/launch?state=booting&dev=0", note: "ignition quarters" },
      { route: "/launch?state=ready&dev=0", note: "ready 38 s ring" },
      { route: "/launch?state=connecting&dev=0", note: "pairing stages" },
    ],
  },
  {
    group: "Streaming · KeepAlive · Cooldown",
    shots: [
      { route: "/streaming?state=streaming&dev=0", note: "live metrics + sparkline" },
      { route: "/keepalive?state=keepalive&dev=0", note: "pilot light holding" },
      { route: "/cooldown?state=cooldown&dev=0", note: "cooldown ring" },
    ],
  },
  {
    group: "Utility",
    shots: [
      { route: "/history?dev=0", note: "ledger + 14-day chart" },
      { route: "/logs?dev=0", note: "logs · session tab" },
      { route: "/settings?dev=0", note: "settings · account pane" },
      { route: "/errors/serversfull?dev=0", note: "error · queue CTA" },
      { route: "/?fast=1&state=streaming&dev=0", note: "fast clock · minutes drain" },
      { route: "/?night=1&dev=0", note: "night plan · start disabled" },
      { route: "/?maintenance=full&dev=0", note: "maintenance modal" },
      { route: "/?update=1&dev=0", note: "update banner" },
    ],
  },
];

/** Dev states — the hidden matrix. Every state, one click or one deep link away. */
export function DevStatesScreen() {
  const nav = useNavigate();
  const n = useNova();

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
    <ScreenShell>
      <div className="devx-wrap">
        <div className="devx-scroll nova-scroll">
          <header className="devx-head">
            <p className="devx-kicker">DEV · STATE MATRIX</p>
            <h2 className="devx-title">Every screen, every state</h2>
            <p className="devx-sub">
              {n.demo ? (
                <>
                  Jump the machine anywhere, inject any failure, flip the demo clock. Deep links do
                  the same: <span className="mono">?state=streaming</span>,{" "}
                  <span className="mono">?error=serversfull</span>,{" "}
                  <span className="mono">?scenario=brief</span>, <span className="mono">?fast=1</span>.
                </>
              ) : (
                <>Every screen, one click or one deep link away. The host owns the machine.</>
              )}
            </p>
            {!n.demo && (
              <p className="devx-hostnote">
                <Dot tone="quiet" />
                Host mode: these are read-only previews; actions are no-ops.
              </p>
            )}
          </header>

          <section className="devx-group">
            <h3 className="devx-kicker">MACHINE STATES</h3>
            <div className="devx-btns">
              {STATES.map((s) => (
                <Btn
                  key={s}
                  variant={n.snapshot.state === s ? "primary" : "quiet"}
                  className="btn-sm mono"
                  aria-pressed={n.snapshot.state === s}
                  onClick={() => jump(s)}
                >
                  {s}
                </Btn>
              ))}
            </div>
          </section>

          <section className="devx-group">
            <h3 className="devx-kicker">ERROR INJECTIONS</h3>
            <div className="devx-btns">
              {ERROR_ORDER.map((e) => (
                <Btn
                  key={e}
                  variant={n.snapshot.error === e ? "danger" : "quiet"}
                  className="btn-sm mono"
                  title={ERROR_NOTES[e]}
                  aria-pressed={n.snapshot.error === e}
                  onClick={() => {
                    nova.injectError(e as ErrorReason);
                    nav(`/errors/${e}`);
                  }}
                >
                  {e}
                </Btn>
              ))}
              <Btn variant="ghost" className="btn-sm mono" onClick={() => nova.clearError()}>
                clear error
              </Btn>
            </div>
          </section>

          <section className="devx-group">
            <h3 className="devx-kicker">DEMO FLAGS</h3>
            <div className="devx-btns">
              <Btn
                variant={n.flags.fastClock ? "primary" : "quiet"}
                className="btn-sm mono"
                aria-pressed={n.flags.fastClock}
                onClick={() => nova.setFlag({ fastClock: !n.flags.fastClock })}
              >
                fast clock {n.flags.fastClock ? "on" : "off"}
              </Btn>
              <Btn
                variant={n.flags.nightPlan ? "warn" : "quiet"}
                className="btn-sm mono"
                aria-pressed={n.flags.nightPlan}
                onClick={() => nova.setFlag({ nightPlan: !n.flags.nightPlan })}
              >
                night plan
              </Btn>
              <Btn
                variant={n.flags.queueNextBoot ? "warn" : "quiet"}
                className="btn-sm mono"
                aria-pressed={n.flags.queueNextBoot}
                onClick={() => nova.setFlag({ queueNextBoot: !n.flags.queueNextBoot })}
              >
                queue next boot
              </Btn>
              <Btn
                variant={n.flags.updateAvailable ? "primary" : "quiet"}
                className="btn-sm mono"
                aria-pressed={n.flags.updateAvailable}
                onClick={() => nova.setFlag({ updateAvailable: !n.flags.updateAvailable })}
              >
                update available
              </Btn>
              {(["none", "partial", "full"] as const).map((m) => (
                <Btn
                  key={m}
                  variant={n.flags.maintenance === m ? "warn" : "quiet"}
                  className="btn-sm mono"
                  aria-pressed={n.flags.maintenance === m}
                  onClick={() => nova.setFlag({ maintenance: m })}
                >
                  maintenance {m}
                </Btn>
              ))}
            </div>
          </section>

          <section className="devx-group">
            <h3 className="devx-kicker">PLAN SCENARIOS</h3>
            <div className="devx-btns">
              {SCENARIOS.map((s) => (
                <Btn
                  key={s}
                  variant={n.scenario === s ? "primary" : "quiet"}
                  className="btn-sm mono"
                  aria-pressed={n.scenario === s}
                  onClick={() => nova.setScenario(s)}
                  title={
                    s === "mid"
                      ? "the design frame · 1,287 of 2,400 left"
                      : s === "low"
                        ? "186 left — inside the reserve"
                        : s === "fresh"
                          ? "brand new plan · empty history"
                          : "the brief's numbers · 8,761 min left of 180 h, 29 days"
                  }
                >
                  {s}
                </Btn>
              ))}
            </div>
          </section>

          <div className="devx-panels">
            <section className="devx-panel devx-panel-preview" aria-labelledby="devx-tray-title">
              <div className="devx-panel-head">
                <h3 className="devx-kicker" id="devx-tray-title">
                  TRAY + NOTIFICATION PREVIEWS
                </h3>
              </div>
              <div className="devx-tray">
                <div className="devx-tray-head">
                  <Dot tone="mint" breathe />
                  Antcloud
                </div>
                <button type="button" onClick={() => jump("Idle")}>
                  Open dashboard
                </button>
                <button type="button" onClick={() => jump("Booting")}>
                  Start PC
                </button>
                <button type="button" onClick={() => nova.toggleKeepAlive()}>
                  Keep alive — {n.snapshot.keepAliveEnabled ? "on" : "off"}
                </button>
                <button type="button" onClick={() => jump("Cooldown")}>
                  Cooldown…
                </button>
                <button type="button" onClick={() => nav("/")}>
                  Quit
                </button>
              </div>
              <p className="devx-notif-label">NOTIFICATIONS</p>
              <div className="devx-notifs">
                <div className="devx-notif" data-tone="mint">
                  <Dot tone="mint" breathe />
                  VM ready — launch within 38 s
                </div>
                <div className="devx-notif" data-tone="amber">
                  <Dot tone="amber" />
                  10 minutes left
                </div>
              </div>
            </section>

            <section className="devx-panel devx-panel-shots" aria-labelledby="devx-shots-title">
              <div className="devx-panel-head">
                <h3 className="devx-kicker" id="devx-shots-title">
                  SCREENSHOT / ROUTE CHECKLIST
                </h3>
                <span className="devx-panel-meta mono">1440×900 · 1280×800</span>
              </div>
              <div className="devx-shots nova-scroll" tabIndex={0} aria-label="Screenshot routes">
                {SHOT_GROUPS.map((g) => (
                  <div className="devx-shot-group" key={g.group}>
                    <p className="devx-shot-group-title">{g.group}</p>
                    <ul className="devx-shot-list">
                      {g.shots.map((s) => (
                        <li className="devx-shot" key={s.route}>
                          <code className="devx-shot-route mono">{s.route}</code>
                          <span className="devx-shot-note">{s.note}</span>
                        </li>
                      ))}
                    </ul>
                  </div>
                ))}
              </div>
            </section>
          </div>
        </div>
      </div>
    </ScreenShell>
  );
}
