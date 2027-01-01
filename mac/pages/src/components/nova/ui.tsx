"use client";

import { useContext, useLayoutEffect, useRef, type ButtonHTMLAttributes, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { Link, useLocation } from "react-router-dom";
import { useNova } from "@/lib/nova/useNova";
import { glide } from "@/lib/nova/motion";
import { fmtClock, fmtDur, fmtRtt, rigLabel, rttKnown } from "@/lib/nova/format";
import type { SessionState } from "@/lib/nova/types";
import { cn } from "@/lib/utils";
import { TitleBarSlot } from "./Frame";
import { NovaMark } from "./NovaMark";
import { Vega } from "./Vega";

/* ————————————————————————————— chrome ——————————————————————————————— */

/** The four-quarter PC ring, standalone — ignition, connect and home share it. */
export function MachineRing({ lit, warn = false, size = 260 }: { lit: number; warn?: boolean; size?: number }) {
  const CX = 160;
  const CY = 160;
  const R = 118;
  const rad = (d: number) => (d * Math.PI) / 180;
  const at = (deg: number, r: number) => ({
    x: CX + r * Math.cos(rad(deg)),
    y: CY - r * Math.sin(rad(deg)),
  });
  const n2 = (x: number) => x.toFixed(2);
  const quarter = (k: number) => {
    const a = at(90 - 90 * k - 13, R);
    const b = at(90 - 90 * (k + 1) + 13, R);
    return `M ${n2(a.x)} ${n2(a.y)} A ${R} ${R} 0 0 1 ${n2(b.x)} ${n2(b.y)}`;
  };
  return (
    <svg
      width={size}
      height={size}
      viewBox="30 30 260 260"
      className="boot-ring"
      aria-hidden="true"
      style={size !== 260 ? { width: size, height: size } : undefined}
    >
      {[0, 1, 2, 3].map((k) => (
        <path key={k} d={quarter(k)} fill="none" stroke="var(--rule)" strokeWidth={2} />
      ))}
      <g>
        {[0, 1, 2, 3].map((k) => (
          <path
            key={k}
            d={quarter(k)}
            pathLength={1}
            fill="none"
            stroke={warn ? "var(--amber)" : "var(--mint)"}
            strokeWidth={3.5}
            strokeDasharray={1}
            strokeDashoffset={k < lit ? 0 : 1}
            style={{ transition: "stroke-dashoffset var(--dur-in) var(--ease-out)" }}
          />
        ))}
      </g>
      <circle cx={CX} cy={CY} r={4} fill={lit >= 4 ? (warn ? "var(--amber)" : "var(--mint)") : "var(--ink-4)"} />
    </svg>
  );
}

export function MachineIdent() {
  const n = useNova();
  const region = n.machine.region.trim();
  // Only what is known: a header is no place for "not measured".
  const known = [
    region && region !== "Unknown" ? region : null,
    rttKnown(n.machine.rttMs) ? fmtRtt(n.machine.rttMs) : null,
  ].filter(Boolean);
  return (
    <p className="scr-ident">
      <span className="scr-ident-name" title={rigLabel(n.plan, n.machine.name)}>
        {rigLabel(n.plan, n.machine.name)}
      </span>
      {known.length > 0 && <span className="scr-ident-meta">{known.join(", ")}</span>}
    </p>
  );
}

const STATE_LABEL: Record<SessionState, string> = {
  LoggedOut: "Signed out",
  Idle: "PC is off",
  Starting: "Starting",
  Booting: "Starting",
  Ready: "PC is ready",
  Connecting: "Connecting",
  Streaming: "Streaming",
  KeepAlive: "PC kept on",
  Cooldown: "Shutting down",
  Error: "Problem",
};

/** The page of the running session. While there is one it gets its own menu item. */
const SESSION_ROUTE: Partial<Record<SessionState, string>> = {
  Starting: "/launch",
  Booting: "/launch",
  Ready: "/launch",
  Connecting: "/launch",
  Streaming: "/streaming",
  KeepAlive: "/keepalive",
  Cooldown: "/cooldown",
};

/** Pages without a menu item of their own light up the one they belong to. */
const PARENT_PAGE: Record<string, string> = {
  "/stream-settings": "/settings",
  "/controller": "/settings",
};

let lastNavSpot: DOMRect | null = null;

export function MainNav() {
  const { pathname } = useLocation();
  const n = useNova();
  const state = n.snapshot.state;
  const recording = n.recording?.state === "Recording" ? n.recording : null;
  const session = SESSION_ROUTE[state];
  const current = PARENT_PAGE[pathname] ?? pathname;
  const signedOutLegal = state === "LoggedOut" && pathname === "/legal";
  // The page under the menu is new each time; the highlight glides over from its last place.
  const nav = useRef<HTMLElement>(null);
  useLayoutEffect(() => {
    const now = nav.current?.querySelector<HTMLElement>("[aria-current]");
    if (now && lastNavSpot) glide(now, lastNavSpot);
    lastNavSpot = now?.getBoundingClientRect() ?? null;
  }, [current]);
  const pages = [
    { to: "/", label: "Home" },
    ...(session ? [{ to: session, label: n.snapshot.error === "stopNotSent" ? "May still be on" : STATE_LABEL[state], live: true }] : []),
    { to: "/history", label: "History" },
    { to: "/speedtest", label: "Speed test" },
    { to: "/settings", label: "Settings" },
  ];
  return (
    <nav ref={nav} className="main-nav" aria-label="Main menu">
      {signedOutLegal ? (
        <Link to="/login">Back to sign in</Link>
      ) : (
        pages.map((p) => (
          <Link key={p.to} to={p.to} aria-current={current === p.to ? "page" : undefined}>
            {"live" in p && <Dot tone={recording ? "danger" : "mint"} breathe />}
            {p.label}
            {"live" in p && recording && (
              <span className="nav-rec mono" aria-label="Recording">
                {fmtClock(Math.floor(recording.elapsedMs / 1000))}
              </span>
            )}
          </Link>
        ))
      )}
    </nav>
  );
}

/** One header for every page: where you are, where you can go, whose PC it is.
 *  It never animates in, so the menu stays put while the page under it changes. */
export function TopBar() {
  const slot = useContext(TitleBarSlot);
  const signedIn = useNova().snapshot.state !== "LoggedOut";
  const header = (
    <header className="scr-top">
      <Link to="/" className="wordmark" aria-label="Antcloud home">
        <NovaMark size={22} live={false} />
        ANTCLOUD
      </Link>
      <MainNav />
      <div className="scr-right">
        <MachineIdent />
        {signedIn && <Vega />}
      </div>
    </header>
  );
  return slot ? createPortal(header, slot) : header;
}

export function StateChip() {
  const n = useNova();
  const s = n.snapshot.state;
  const tone =
    s === "Streaming" || s === "Ready"
      ? "mint"
      : s === "Starting" || s === "Booting" || s === "Connecting" || s === "KeepAlive"
        ? "amber"
        : s === "Error"
          ? "danger"
          : s === "Cooldown"
            ? "warn"
            : "quiet";
  return (
    <span className="chip chip-state">
      <Dot tone={tone === "warn" ? "amber" : tone === "quiet" ? "quiet" : tone} breathe={tone === "mint" || tone === "amber"} />
      {n.snapshot.error === "stopNotSent" ? "May still be on" : STATE_LABEL[s]}
    </span>
  );
}

export function ScreenShell({
  children,
  footer = true,
}: {
  children: ReactNode;
  footer?: boolean;
}) {
  return (
    <div className="scr nova-frame">
      <TopBar />
      <main className="scr-main">{children}</main>
      {footer && <ScreenFoot />}
    </div>
  );
}

/** The rarely needed pages, shared by the shell footer and the dashboard's bottom bar. */
export function PageLinks({ className }: { className?: string }) {
  const { demo } = useNova();
  return (
    <nav className={cn("scr-foot-links", className)} aria-label="More pages">
      <Link to="/logs">Logs</Link>
      <Link to="/legal">Legal</Link>
      {demo && <Link to="/dev/states">Dev</Link>}
    </nav>
  );
}

export function ScreenFoot() {
  const n = useNova();
  return (
    <footer className="scr-foot">
      <PageLinks />
      <div className="scr-foot-right">
        {n.plan && (
          <span className="scr-foot-plan">
            {fmtDur(Math.ceil(n.remaining - 1e-6))} left
          </span>
        )}
        {/* A running session already has its place in the menu. */}
        {!SESSION_ROUTE[n.snapshot.state] && <StateChip />}
      </div>
    </footer>
  );
}

/* ————————————————————————————— controls ——————————————————————————————— */

type BtnVariant = "primary" | "quiet" | "warn" | "danger" | "ghost";

export function Btn({
  variant = "quiet",
  className,
  ...props
}: ButtonHTMLAttributes<HTMLButtonElement> & { variant?: BtnVariant }) {
  return <button type="button" className={cn("btn", `btn-${variant}`, className)} {...props} />;
}

export function Dot({
  tone = "quiet",
  breathe = false,
  className,
}: {
  tone?: "mint" | "amber" | "danger" | "quiet";
  breathe?: boolean;
  className?: string;
}) {
  return (
    <span
      aria-hidden="true"
      className={cn(
        "dot",
        `dot-${tone}`,
        breathe && "dot-breathe",
        className,
      )}
    />
  );
}

export function Toggle({
  checked,
  onChange,
  label,
  disabled = false,
}: {
  checked: boolean;
  onChange: (v: boolean) => void;
  label: string;
  disabled?: boolean;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      aria-label={label}
      className="sw"
      data-on={checked || undefined}
      disabled={disabled}
      onClick={() => onChange(!checked)}
    >
      <span className="sw-knob" />
    </button>
  );
}

export function Chip({
  children,
  tone = "plate",
  className,
}: {
  children: ReactNode;
  tone?: "plate" | "mint" | "amber" | "danger" | "outline";
  className?: string;
}) {
  return <span className={cn("chip", `chip-${tone}`, className)}>{children}</span>;
}

export function Label({ children, className }: { children: ReactNode; className?: string }) {
  return <p className={cn("lab", className)}>{children}</p>;
}

export function Seg<T extends string>({
  options,
  value,
  onChange,
  ariaLabel,
  disabled = false,
}: {
  options: readonly T[];
  value: T;
  onChange: (v: T) => void;
  ariaLabel: string;
  disabled?: boolean;
}) {
  return (
    <div className="seg" role="radiogroup" aria-label={ariaLabel}>
      {options.map((o) => (
        <button
          key={o}
          type="button"
          role="radio"
          aria-checked={o === value}
          className={cn("seg-opt", o === value && "seg-on")}
          disabled={disabled}
          onClick={() => onChange(o)}
        >
          {o}
        </button>
      ))}
    </div>
  );
}

export function KeyCap({ children }: { children: ReactNode }) {
  return <kbd className="keycap">{children}</kbd>;
}

/** Counting-down ring — the gauge's core ring, enlarged for a single moment. */
export function Ring({
  frac,
  size = 220,
  stroke = 6,
  children,
  warn = false,
}: {
  frac: number;
  size?: number;
  stroke?: number;
  children?: ReactNode;
  warn?: boolean;
}) {
  const r = (size - stroke) / 2;
  const c = 2 * Math.PI * r;
  return (
    <div className="nova-ring" style={{ width: size, height: size }}>
      <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} aria-hidden="true">
        <circle cx={size / 2} cy={size / 2} r={r} fill="none" stroke="var(--rule-faint)" strokeWidth={stroke} />
        <circle
          cx={size / 2}
          cy={size / 2}
          r={r}
          fill="none"
          stroke={warn ? "var(--amber)" : "var(--mint)"}
          strokeWidth={stroke}
          strokeLinecap="round"
          strokeDasharray={c}
          strokeDashoffset={c * (1 - Math.max(0, Math.min(1, frac)))}
          transform={`rotate(-90 ${size / 2} ${size / 2})`}
          style={{ transition: "stroke-dashoffset 250ms linear" }}
        />
      </svg>
      <div className="ring-body">{children}</div>
    </div>
  );
}

/** At most this many points are drawn, however long the window behind them is. */
export const SPARKLINE_MAX_POINTS = 120;

/**
 * One value for each group of readings, evenly spread over the whole window.
 * Each group keeps its highest reading so a short peak is not lost, and the
 * newest reading is always the last point.
 */
export function sparklinePoints(
  values: readonly number[],
  maxPoints = SPARKLINE_MAX_POINTS,
): number[] {
  if (values.length === 0) return [];
  if (maxPoints <= 1) return [values[values.length - 1]];
  if (values.length <= maxPoints) return values.slice();
  const out: number[] = [];
  const count = values.length - 1;
  const groups = maxPoints - 1;
  for (let i = 0; i < groups; i++) {
    const start = Math.floor((i * count) / groups);
    const end = Math.floor(((i + 1) * count) / groups);
    let peak = values[start];
    for (let j = start + 1; j < end; j++) {
      if (values[j] > peak) peak = values[j];
    }
    out.push(peak);
  }
  out.push(values[count]);
  return out;
}

/** Network sparkline: latency/bitrate tail, amber above the warn threshold. */
export function Sparkline({
  values,
  width = 480,
  height = 64,
  warnAbove,
}: {
  values: number[];
  width?: number;
  height?: number;
  warnAbove?: number;
}) {
  const pad = 3;
  const data = sparklinePoints(values);
  if (data.length < 2) {
    return (
      <svg width={width} height={height} aria-hidden="true">
        <line x1={0} y1={height - pad} x2={width} y2={height - pad} stroke="var(--rule-faint)" strokeWidth={1} strokeDasharray="2 4" />
      </svg>
    );
  }
  const max = Math.max(...data, warnAbove ?? 0) * 1.15;
  const min = Math.min(...data) * 0.85;
  const span = Math.max(1e-6, max - min);
  const x = (i: number) => pad + ((width - 2 * pad) * i) / (data.length - 1);
  const y = (v: number) => height - pad - ((height - 2 * pad) * (v - min)) / span;
  const runs: Array<{ warn: boolean; pts: string }> = [];
  let cur: Array<string> = [];
  let curWarn = false;
  data.forEach((v, i) => {
    const w = warnAbove != null && v > warnAbove;
    if (w !== curWarn && cur.length > 1) {
      runs.push({ warn: curWarn, pts: cur.join(" ") });
      cur = [cur[cur.length - 1]];
    }
    curWarn = w;
    cur.push(`${x(i).toFixed(1)},${y(v).toFixed(1)}`);
  });
  if (cur.length > 1) runs.push({ warn: curWarn, pts: cur.join(" ") });
  return (
    <svg width={width} height={height} aria-hidden="true" className="spark">
      {runs.map((r, i) => (
        <polyline
          key={i}
          points={r.pts}
          fill="none"
          stroke={r.warn ? "var(--amber)" : "var(--mint-deep)"}
          strokeWidth={1.5}
          strokeLinejoin="round"
        />
      ))}
      {warnAbove != null && (
        <line
          x1={pad}
          y1={y(warnAbove)}
          x2={width - pad}
          y2={y(warnAbove)}
          stroke="var(--amber-deep)"
          strokeWidth={1}
          strokeDasharray="2 5"
          opacity={0.7}
        />
      )}
    </svg>
  );
}

export function Rule({ className }: { className?: string }) {
  return <hr className={cn("nova-rule", className)} aria-hidden="true" />;
}
