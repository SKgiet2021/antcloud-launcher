"use client";

import { useRef, useState, type KeyboardEvent, type PointerEvent } from "react";
import { Link, useNavigate } from "react-router-dom";
import "../../../styles/screens/home.css";
import { SweepTime, TimeOdometer } from "../Odometer";
import { useGaugeSweep } from "@/lib/nova/useGaugeSweep";
import { useNova } from "@/lib/nova/useNova";
import { FileTray } from "../FileTray";
import { dismissErrorToIdle, goStart, requestStop } from "@/lib/nova/sessionActions";
import { endedLabel, fmtClock, fmtDate, fmtDay, fmtDur, fmtMMSS, fmtPlanTotal, fmtTime, resetText, justEnded, streamLine } from "@/lib/nova/format";
import { STOP_NOT_SENT } from "@/lib/nova/failureText";
import { BOOT_STEPS, type Segment } from "@/lib/nova/types";
import { forgetGame } from "@/lib/nova/useGames";
import { GameShelf } from "../GameShelf";
import { LeaveChoice } from "../LeaveChoice";
import { NextStartCard } from "../NextStartCard";
import { PageLinks, TopBar } from "../ui";

/* Geometry: a 270° scale opening at the bottom, where the controls live. */
const CX = 720;
const CY = 448;
const R = 296;
const CORE = 222;
const START = 225;
const SPAN = 270;

const rad = (d: number) => (d * Math.PI) / 180;
const at = (deg: number, r: number) => ({
  x: CX + r * Math.cos(rad(deg)),
  y: CY - r * Math.sin(rad(deg)),
});
const n2 = (x: number) => x.toFixed(2);

const NICE = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10];
function tickStep(total: number) {
  if (!(total > 0)) return 1; // log10(0) = -Infinity → step 0 → infinite tick loop
  const raw = total / 8;
  const pow = 10 ** Math.floor(Math.log10(raw));
  const base = raw / pow;
  const nice = NICE.find((x) => base <= x + 1e-9) ?? 10;
  return nice * pow || 1;
}

/** Arc along the scale from v1 to v2 (clockwise when v2 > v1). */
function arc(v1: number, v2: number, r: number, total: number) {
  const angleOf = (v: number) => START - (SPAN * v) / total;
  const a = at(angleOf(v1), r);
  const b = at(angleOf(v2), r);
  const sweep = v2 > v1 ? 1 : 0;
  const large = (SPAN * Math.abs(v2 - v1)) / total > 180 ? 1 : 0;
  return `M ${n2(a.x)} ${n2(a.y)} A ${r} ${r} 0 ${large} ${sweep} ${n2(b.x)} ${n2(b.y)}`;
}

/** One of the four PC lamps (one per boot step), clockwise from the top. */
function quarter(k: number) {
  const a = at(90 - 90 * k - 13, CORE);
  const b = at(90 - 90 * (k + 1) + 13, CORE);
  return `M ${n2(a.x)} ${n2(a.y)} A ${CORE} ${CORE} 0 0 1 ${n2(b.x)} ${n2(b.y)}`;
}

type MachineStatus = "off" | "booting" | "connecting" | "ready" | "running" | "held" | "stopping";

type DetailLabel = { key: string; side: "left" | "right"; y: number; h: number; r: number };
type DetailPlacement = { x: number; y: number };

/** Keep the arc-label design, but push colliding labels apart vertically and
 *  recalculate x on that radius so no label can cross the gauge line. */
function spreadDetailLabels(items: DetailLabel[]): Record<string, DetailPlacement> {
  const out: Record<string, DetailPlacement> = {};
  for (const side of ["left", "right"] as const) {
    const list = items.filter((item) => item.side === side).sort((a, b) => a.y - b.y);
    if (list.length === 0) continue;

    const collides = list.some(
      (item, i) => i > 0 && item.y - list[i - 1].y < (item.h + list[i - 1].h) / 2 + 10,
    );
    const gap = 22;
    let cursor = 0;
    if (collides) {
      const total = list.reduce((sum, item) => sum + item.h, 0) + gap * (list.length - 1);
      const mean = list.reduce((sum, item) => sum + item.y, 0) / list.length;
      cursor = Math.max(150, Math.min(632 - total, mean - total / 2));
    }

    for (const item of list) {
      const y = collides ? cursor + item.h / 2 : item.y;
      const dy = Math.max(-item.r + 1, Math.min(item.r - 1, y - CY));
      const dx = Math.sqrt(Math.max(0, item.r * item.r - dy * dy)) + 10;
      out[item.key] = {
        x: side === "right" ? CX + dx : CX - dx,
        y,
      };
      cursor += item.h + gap;
    }
  }
  return out;
}

/**
 * Home — the selected Fuel Gauge frame, live. The plan's remaining minutes are
 * the needle's whole world; the PC is the four-quarter ring at its core; the
 * keep-alive pilot light and the start throw switch sit in the gauge's open base.
 */
export function DashboardScreen() {
  const nav = useNavigate();
  const n = useNova();
  const [hover, setHover] = useState(false);
  const [focused, setFocused] = useState(false);
  const [pinned, setPinned] = useState(false);
  const open = hover || focused || pinned;

  // The gauge scale needs a non-zero total: before the host delivers a plan
  // (fresh install, signed out) totalMinutes is 0, which sends tickStep's step
  // to 0 and the tick loop below into an infinite push (OOM). Clamp to 1 — the
  // gauge simply reads empty until the plan arrives.
  const total = Math.max(1, n.totalMinutes);
  // Signed in, and the account has no hours of its own: a new account.
  const noPlan = n.plan !== null && n.totalMinutes <= 0;
  const reserve = Math.min(n.reserveMinutes, total);
  const angleOf = (v: number) => START - (SPAN * v) / total;
  const step = tickStep(total);
  const TICKS: number[] = [];
  if (Number.isFinite(step) && step > 0) {
    for (let v = 0; v <= total; v += step) TICKS.push(v);
  }

  const status: MachineStatus =
    n.snapshot.state === "Starting" || n.snapshot.state === "Booting"
      ? "booting"
      : n.snapshot.state === "Ready"
        ? "ready"
        : n.snapshot.state === "Streaming"
          ? "running"
          : n.snapshot.state === "KeepAlive"
            ? "held"
            : n.snapshot.state === "Connecting"
              ? "connecting"
            : n.snapshot.state === "Cooldown"
              ? "stopping"
              : "off";

  const on =
    status === "booting" || status === "ready" || status === "running" || status === "held" || status === "connecting";
  const locked = status === "booting" || status === "stopping";

  /* Every home entry sweeps the needle and odometer from empty to the tank. */
  const { value: sweptRemaining, sweeping } = useGaugeSweep(n.remaining);
  const shown = Math.max(0, Math.ceil(sweptRemaining - 1e-6));
  const finalShown = Math.max(0, Math.ceil(n.remaining - 1e-6));
  const lit = status === "running" || status === "held" || status === "ready" || status === "connecting" ? 4 : status === "booting" ? n.bootStep : 0;
  const proj = n.projection;

  /* Arc labels are lovely until the spent minutes bunch into a few degrees.
     Spread those labels apart vertically instead of introducing a new panel. */
  const detailLabels: DetailLabel[] = [];
  for (const s of n.segments) {
    if (s.kind === "live") continue;
    const p = at(angleOf((s.from + s.to) / 2), R + 38);
    detailLabels.push({ key: s.id, side: p.x >= CX ? "right" : "left", y: p.y, h: 20, r: R + 38 });
  }
  const projAnchorValue =
    proj.kind === "lasts" ? proj.leftAtReset : proj.kind === "burning" ? n.remaining / 2 : null;
  if (projAnchorValue != null) {
    const p = at(angleOf(projAnchorValue), R + 44);
    detailLabels.push({
      key: "projection",
      side: p.x >= CX ? "right" : "left",
      y: p.y,
      h: 42,
      r: R + 44,
    });
  }
  const labelY = spreadDetailLabels(detailLabels);

  const onMove = (e: PointerEvent<HTMLDivElement>) => {
    const r = e.currentTarget.getBoundingClientRect();
    const k = r.width / 1440;
    const p = { x: (e.clientX - r.left) / k, y: (e.clientY - r.top) / k };
    const inGauge = Math.hypot(p.x - CX, p.y - CY) < R + 64;
    const inControls = p.y > 660 && Math.abs(p.x - CX) < 340;
    setHover(inGauge && !inControls);
  };

  const switchLocked = locked || (status === "off" && n.flags.nightPlan && !n.night.isOpen);
  const throwSwitch = () => {
    if (status === "off") {
      // A plain start opens no game, even right after one was clicked and left.
      forgetGame();
      if (n.snapshot.state === "Error") void dismissErrorToIdle().then(() => goStart(nav));
      else goStart(nav);
    } else void requestStop();
  };
  const coolLabel = fmtMMSS(n.cooldownSecLeft ?? 0);

  return (
    <div className="nova-frame fg" onPointerMove={onMove} onPointerLeave={() => setHover(false)}>
      <h1 className="sr-only">Antcloud home</h1>

      <TopBar />
      <GameShelf />
      <FileTray className="files-home" />

      <footer className="fg-foot">
        <NextStartCard />
        <PageLinks className="fg-links" />
      </footer>

      <div
        role="main"
        className="fg-gauge"
        data-open={open || undefined}
        data-status={status}
        data-sweeping={sweeping || undefined}
      >
        <svg
          className="fg-svg"
          viewBox="0 0 1440 900"
          width={1440}
          height={900}
          role="img"
          aria-label="Plan gauge"
        >
          <path className="fg-track" d={arc(0, total, R, total)} />
          <path
            className="fg-fuel"
            d={arc(0, total, R, total)}
            pathLength={total}
            strokeDasharray={`${total} ${total}`}
            strokeDashoffset={total - sweptRemaining}
          />
          <path className="fg-reserve" d={arc(0, reserve, R + 15, total)} />

          {TICKS.map((v) => {
            const major = v % (step * 2) === 0;
            const a = at(angleOf(v), R - 14);
            const b = at(angleOf(v), major ? R - 30 : R - 22);
            return (
              <line
                key={v}
                className={major ? "fg-tick fg-tick-major" : "fg-tick"}
                x1={a.x}
                y1={a.y}
                x2={b.x}
                y2={b.y}
              />
            );
          })}
          {!noPlan && TICKS.filter((v) => v % (step * 2) === 0).map((v) => {
            const p = at(angleOf(v), R - 50);
            return (
              <text key={v} className="fg-tick-label" x={p.x} y={p.y + 4} textAnchor="middle">
                {v === 0 ? "0" : `${Math.round((v / 60) * 10) / 10} h`}
              </text>
            );
          })}
          <text
            className="fg-reserve-label"
            x={at(angleOf(reserve / 2), R + 34).x - 6}
            y={at(angleOf(reserve / 2), R + 34).y + 10}
            textAnchor="end"
          >
            Reserve
          </text>

          {/* The spent side of the scale, split into the sessions that spent it. */}
          {n.segments.map((s, i) => (
            <Wedge key={s.id} s={s} i={i} total={total} />
          ))}

          {/* Where this is heading: drawn back from the needle when you ask. */}
          {proj.kind === "lasts" && (
            <>
              <path
                className="fg-proj"
                d={arc(n.remaining, proj.leftAtReset, R, total)}
                pathLength={1}
              />
              <line
                className="fg-proj-tick"
                x1={at(angleOf(proj.leftAtReset), R - 13).x}
                y1={at(angleOf(proj.leftAtReset), R - 13).y}
                x2={at(angleOf(proj.leftAtReset), R + 13).x}
                y2={at(angleOf(proj.leftAtReset), R + 13).y}
              />
            </>
          )}
          {proj.kind === "burning" && (
            <path className="fg-proj fg-proj-warn" d={arc(n.remaining, 0, R, total)} pathLength={1} />
          )}

          <g className="fg-needle" style={{ transform: `rotate(${-angleOf(sweptRemaining)}deg)` }}>
            <line x1={CX + R - 17} y1={CY} x2={CX + R + 17} y2={CY} />
          </g>

          {/* The PC: four quarters, one per boot step. */}
          <g className="fg-core">
            {[0, 1, 2, 3].map((k) => (
              <path key={k} className="fg-core-base" d={quarter(k)} />
            ))}
            <g className="fg-core-lit">
              {[0, 1, 2, 3].map((k) => (
                <path key={k} d={quarter(k)} pathLength={1} data-on={k < lit || undefined} />
              ))}
            </g>
          </g>
        </svg>

        <button
          type="button"
          className="fg-readout"
          aria-expanded={open}
          aria-controls="fg-unfold"
          aria-label={`${noPlan ? "No plan yet" : `${fmtDur(finalShown)} of ${fmtPlanTotal(total)} left`}. Show pace and recent sessions.`}
          onFocus={() => setFocused(true)}
          onBlur={() => setFocused(false)}
          onClick={() => setPinned((p) => !p)}
        >
          <span className="fg-num-stack">
            <span className={`fg-num-layer${sweeping ? " is-visible" : ""}`} aria-hidden="true">
              <SweepTime value={sweptRemaining} target={finalShown} className="fg-num" />
            </span>
            <span className={`fg-num-layer${sweeping ? "" : " is-visible"}`} aria-hidden="true">
              <TimeOdometer minutes={sweeping ? finalShown : shown} className="fg-num" />
            </span>
          </span>
          <span className="fg-num-label">
            {noPlan ? "No plan yet" : <>left of <span className="mono">{fmtPlanTotal(total)}</span></>}
          </span>
          {noPlan ? (
            <span className="fg-sub">Pick a plan on the Antcloud website to start your PC</span>
          ) : n.remaining <= 0 ? (
            <span className="fg-sub fg-sub-warn">{resetText(n.resetAt)}</span>
          ) : proj.kind === "burning" && proj.beforeReset ? (
            <span className="fg-sub fg-sub-warn">
              Kept on, empty in <span className="mono">{fmtDur(proj.minutesToZero)}</span>
            </span>
          ) : proj.kind === "short" ? (
            <span className="fg-sub fg-sub-warn">
              At this pace it runs out on {fmtDate(proj.zeroAt)}.{resetText(n.resetAt, " Plan resets ")}
            </span>
          ) : (
            <span className="fg-sub">{resetText(n.resetAt)}</span>
          )}
        </button>

        <p className="fg-status" aria-live="polite">
          {n.snapshot.error === "stopNotSent" ? STOP_NOT_SENT : <StatusLine
            // Closing the app leaves the PC on for up to 90 seconds, and the host
            // cannot say so until Start is pressed.
            maybeOn={
              !n.demo &&
              !n.snapshot.shutDown &&
              justEnded(n.recent[0], n.now) &&
              // Antcloud itself ended these.
              !["plan", "reset"].includes(n.recent[0].ended)
            }
            status={status}
            bootStep={n.bootStep}
            queue={n.queuePosition}
            sessionSec={n.sessionSec}
            heldSec={n.heldSec}
            coolLabel={coolLabel}
          />}
        </p>

        <ul id="fg-unfold" className="fg-unfold" aria-label="Pace and recent sessions">
          {n.segments.map((s, i) => {
            if (s.kind === "live") return null;
            const mid = angleOf((s.from + s.to) / 2);
            const p = at(mid, R + 38);
            const right = Math.cos(rad(mid)) >= -0.05;
            return (
              <li
                key={s.id}
                className="fg-label"
                style={
                  {
                    left: labelY[s.id]?.x ?? p.x,
                    top: labelY[s.id]?.y ?? p.y,
                    "--tx": right ? "0%" : "-100%",
                    "--ox": `${-6 * Math.cos(rad(mid))}px`,
                    "--oy": `${6 * Math.sin(rad(mid))}px`,
                    "--i": i,
                  } as React.CSSProperties
                }
              >
                {s.kind === "earlier" ? (
                  <>
                    <span className="mono fg-l-min">{fmtDur(s.to - s.from)}</span>
                    <span className="fg-l-when">
                      earlier sessions
                    </span>
                  </>
                ) : (
                  s.session && (
                    <>
                      <span className="mono fg-l-min">{fmtDur(s.session.minutes)}</span>
                      <span className="fg-l-when">
                        {fmtDay(s.session.start, n.now)}{" "}
                        <span className="mono">{fmtTime(s.session.start)}</span>
                      </span>
                      {s.session.held > 0 && (
                        <span className="fg-l-held">
                          <span className="fg-swatch" aria-hidden="true" />
                          {endedLabel(s.session).toLowerCase()}
                        </span>
                      )}
                    </>
                  )
                )}
              </li>
            );
          })}
          {proj.kind === "lasts" && <ProjectionLabel v={proj.leftAtReset} x={labelY.projection?.x} y={labelY.projection?.y} note={`About ${fmtDur(proj.leftAtReset)} left${resetText(n.resetAt, " on ")}`} sub={`At ${fmtDur(proj.pace)} a day, like your last 7 days`} warn={false} />}
          {proj.kind === "burning" && (
            <ProjectionLabel
              v={n.remaining / 2}
              x={labelY.projection?.x}
              y={labelY.projection?.y}
              note={`If it stays on, empty in ${fmtDur(proj.minutesToZero)}`}
              sub={`${fmtDate(proj.zeroAt)} ${fmtTime(proj.zeroAt)}${proj.beforeReset ? ", before your reset" : ""}`}
              warn
            />
          )}
        </ul>
      </div>

      <div className="fg-controls">
        <div className="fg-leave">
          <span className="fg-leave-title">When I leave the stream</span>
          <LeaveChoice />
        </div>

        <ThrowSwitch
          on={on}
          locked={switchLocked}
          label={on ? "Stop PC" : "Start PC"}
          onThrow={throwSwitch}
        />

        <div className="fg-caption">
          {/* The switch beside it is the real control; this only makes its name clickable too. */}
          <button
            type="button"
            className="fg-caption-title"
            tabIndex={-1}
            aria-hidden="true"
            disabled={switchLocked}
            onClick={throwSwitch}
          >
            {status === "booting" ? "Starting" : status === "stopping" ? (n.snapshot.error === "stopNotSent" ? "May still be on" : "Shutting down") : on ? "Stop PC" : "Start PC"}
          </button>
          <span className="fg-caption-sub">
            {status === "off" &&
              (n.flags.nightPlan && !n.night.isOpen ? (
                <span className="fg-caption-warn">
                  Your night plan opens {n.night.nextOpen ?? "at 00:30"}
                </span>
              ) : (
                <>
                  {streamLine(n.settings)}
                  <Link to="/stream-settings">Change</Link>
                </>
              ))}
            {status === "booting" && (
              <>
                {n.cooldownSecLeft != null
                  ? "Closing your last session first"
                  : n.queuePosition != null && n.queuePosition !== 0
                    ? "Waiting for a free PC"
                    : BOOT_STEPS[Math.min(n.bootStep, 3)].doing}
                <Link to="/launch">Show</Link>
              </>
            )}
            {status === "ready" && (
              <>
                Turns itself off soon if you don&apos;t connect
                <Link to="/launch">Connect</Link>
              </>
            )}
            {status === "connecting" && (
              <>
                Your PC is on, the stream is opening
                <Link to="/launch">Show</Link>
              </>
            )}
            {status === "running" && (
              <>
                Your stream is open
                <Link to="/streaming">Controls</Link>
              </>
            )}
            {status === "held" && (
              <>
                On without a picture, still using plan time
                <Link to="/keepalive">Connect</Link>
              </>
            )}
            {status === "stopping" && (
              <>
                You can start it again in <span className="mono">{coolLabel}</span>
              </>
            )}
          </span>
        </div>
      </div>
    </div>
  );
}

function StatusLine({
  maybeOn,
  status,
  bootStep,
  queue,
  sessionSec,
  heldSec,
  coolLabel,
}: {
  maybeOn: boolean;
  status: MachineStatus;
  bootStep: number;
  queue: number | null;
  sessionSec: number;
  heldSec: number;
  coolLabel: string;
}) {
  if (status === "booting")
    return queue != null && queue > 0 ? (
      <>
        Number <span className="mono">{queue}</span> in line
      </>
    ) : queue === -1 ? (
      <>Waiting for a free PC</>
    ) : (
      <>
        Starting, step <span className="mono">{Math.min(bootStep + 1, 4)}</span> of{" "}
        <span className="mono">4</span>
      </>
    );
  if (status === "connecting") return <span className="fg-on">Connecting</span>;
  if (status === "ready") return <span className="fg-on">PC is ready</span>;
  if (status === "running")
    return (
      <>
        <span className="fg-on">Streaming</span> <span className="mono">{fmtClock(sessionSec)}</span>
      </>
    );
  if (status === "held")
    return (
      <>
        <span className="fg-on">PC kept on</span> <span className="mono">{fmtDur(heldSec / 60)}</span>
      </>
    );
  if (status === "stopping") return <>Shutting down, {coolLabel} left</>;
  return maybeOn ? <>PC may still be on. Start rejoins it.</> : <>PC is off</>;
}

function Wedge({ s, i, total }: { s: Segment; i: number; total: number }) {
  const len = s.to - s.from;
  const gap = Math.min(5, len / 5);
  const mid = START - (SPAN * (s.from + s.to)) / 2 / total;
  const dx = 12 * Math.cos(rad(mid));
  const dy = -12 * Math.sin(rad(mid));
  const l1 = at(mid, R + 10);
  const l2 = at(mid, R + 24);
  return (
    <g
      key={s.id}
      className={`fg-wedge fg-wedge-${s.kind}`}
      style={
        {
          "--dx": `${dx}px`,
          "--dy": `${dy}px`,
          "--i": i,
        } as React.CSSProperties
      }
    >
      <path d={arc(s.from + gap, s.to - gap, R, total)} />
      {s.held > 0 && (
        <path
          className="fg-held"
          d={arc(s.from + gap, s.from + Math.max(gap + 1, s.held), R, total)}
        />
      )}
      {s.kind !== "live" && <line className="fg-leader" x1={l1.x} y1={l1.y} x2={l2.x} y2={l2.y} />}
    </g>
  );
}

function ProjectionLabel({
  v,
  note,
  sub,
  warn,
  x,
  y,
}: {
  v: number;
  note: string;
  sub: string;
  warn: boolean;
  x?: number;
  y?: number;
}) {
  const n = useNova();
  const total = Math.max(1, n.totalMinutes);
  const angleOf = (x: number) => START - (SPAN * x) / total;
  const mid = angleOf(v);
  const p = at(mid, R + 44);
  const right = Math.cos(rad(mid)) >= 0;
  return (
    <li
      className={`fg-label fg-label-proj ${warn ? "is-warn" : ""}`}
      style={
        {
          left: x ?? p.x,
          top: y ?? p.y,
          "--tx": right ? "0%" : "-100%",
          "--ox": `${-6 * Math.cos(rad(mid))}px`,
          "--oy": `${6 * Math.sin(rad(mid))}px`,
          "--i": 0,
        } as React.CSSProperties
      }
    >
      <span className="fg-p-main">{note}</span>
      <span className="fg-p-sub">{sub}</span>
    </li>
  );
}

/* A throw switch: click it, press Space, use the arrow keys, or drag the handle past halfway. */
function ThrowSwitch({
  on,
  locked,
  label,
  onThrow,
}: {
  on: boolean;
  locked: boolean;
  label: string;
  onThrow: () => void;
}) {
  const TRAVEL = 60;
  const drag = useRef<{ y0: number; moved: boolean; scale: number } | null>(null);
  const offsetRef = useRef<number | null>(null);
  const [offset, setOffset] = useState<number | null>(null);
  const rest = on ? TRAVEL : 0;
  const pos = offset ?? rest;

  const set = (v: number | null) => {
    offsetRef.current = v;
    setOffset(v);
  };
  const down = (e: PointerEvent<HTMLButtonElement>) => {
    if (locked || e.button !== 0) return;
    const el = e.currentTarget;
    el.setPointerCapture(e.pointerId);
    drag.current = {
      y0: e.clientY,
      moved: false,
      scale: el.getBoundingClientRect().height / el.offsetHeight,
    };
    set(rest);
  };
  const move = (e: PointerEvent<HTMLButtonElement>) => {
    const d = drag.current;
    if (!d) return;
    const dy = (d.y0 - e.clientY) / d.scale;
    // A click with an unsteady hand must still count as a click.
    if (Math.abs(dy) > 10) d.moved = true;
    set(Math.min(TRAVEL, Math.max(0, rest + dy)));
  };
  const up = () => {
    const d = drag.current;
    if (!d) return;
    drag.current = null;
    const p = offsetRef.current ?? rest;
    const commit = !d.moved || (on ? p < TRAVEL / 2 : p > TRAVEL / 2);
    set(null);
    if (commit) onThrow();
  };
  const click = (e: KeyboardEvent<HTMLButtonElement> | { detail: number }) => {
    // Pointer throws are handled on release; this catches Enter and Space.
    if ((e as { detail: number }).detail === 0 && !locked) onThrow();
  };
  const key = (e: KeyboardEvent<HTMLButtonElement>) => {
    if (locked) return;
    if ((e.key === "ArrowUp" && !on) || (e.key === "ArrowDown" && on)) {
      e.preventDefault();
      onThrow();
    }
  };

  return (
    <button
      type="button"
      role="switch"
      aria-checked={on}
      aria-label={label}
      aria-disabled={locked || undefined}
      className="fg-switch"
      data-on={on || undefined}
      data-dragging={offset !== null || undefined}
      onPointerDown={down}
      onPointerMove={move}
      onPointerUp={up}
      onPointerCancel={() => {
        drag.current = null;
        set(null);
      }}
      onClick={click}
      onKeyDown={key}
    >
      <span className="fg-switch-slot" />
      <span className="fg-switch-handle" style={{ transform: `translateY(${-pos}px)` }}>
        <span className="fg-switch-grip" />
      </span>
    </button>
  );
}
