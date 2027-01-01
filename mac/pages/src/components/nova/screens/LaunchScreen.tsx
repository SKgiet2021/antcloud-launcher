"use client";

import { useEffect, useRef, useState } from "react";
import { Navigate, useLocation, useNavigate } from "react-router-dom";
import {
  AppWindow,
  ArrowLeftRight,
  Check,
  Circle,
  Cpu,
  Gauge,
  HardDrive,
  Link2,
  Loader2,
  MonitorPlay,
  Play,
  Power,
  Radar,
  SlidersHorizontal,
  TriangleAlert,
  Waypoints,
  Wifi,
} from "lucide-react";
import type { ReactNode } from "react";
import "../../../styles/screens/flow.css";
import "../../../styles/screens/launch.css";
import { failureText } from "@/lib/nova/failureText";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { PendingGame } from "../GameShelf";
import { LeaveChoice } from "../LeaveChoice";
import { StreamChoice } from "../StreamChoice";
import { MachineRing, ScreenShell, Btn, Ring, Chip, Dot } from "../ui";
import { fmtDur, resetText, presetLabel, rttKnown, streamLine } from "@/lib/nova/format";
import {
  BOOT_STEPS,
  CONNECT_STAGES,
  READY_WINDOW_S,
  type HostCaps,
  type StreamPreset,
} from "@/lib/nova/types";
import { Odometer } from "../Odometer";
import {
  forgetStartWish,
  inQueue,
  requestStartOver,
  requestStop,
  startAgainPending,
  startWished,
} from "@/lib/nova/sessionActions";
import { deviceName, usePlatform } from "@/lib/nova/platform";
import { whileShown } from "@/lib/nova/onScreen";

/* ————————————————————————————— phases ——————————————————————————————— */

type Phase = "preflight" | "ignition" | "ready" | "connect";

const PHASES: { id: Phase; label: string }[] = [
  { id: "preflight", label: "Check" },
  { id: "ignition", label: "Start" },
  { id: "ready", label: "Ready" },
  { id: "connect", label: "Connect" },
];

/** The host looks for a free PC this often; the ring shows the time to the next look. */
const CHECK_EVERY_S = 30;

/** After a lost connection Antcloud holds the old session this long. */
const LAST_SESSION_S = 90;

/** Whole seconds until the host looks for a free PC again; 0 while it is looking. */
function useSecondsToNextCheck(): number {
  const { queueNextAttemptAt } = useNova();
  const due = queueNextAttemptAt ? new Date(queueNextAttemptAt).getTime() : null;
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (due == null) return;
    setNow(Date.now());
    return whileShown(() => setNow(Date.now()), 500);
  }, [due]);
  return due == null ? 0 : Math.max(0, Math.round((due - now) / 1000));
}

/** Seconds that run down. A wait without a number would be an unexplained spinner. */
function WaitRing({ left, of, label, due }: { left: number; of: number; label: string; due: string }) {
  return (
    <Ring frac={left / of} size={240} warn>
      {left > 0 ? (
        <div>
          <div className="ready-count">{left}</div>
          <p className="lab wait-lab">{label}</p>
        </div>
      ) : (
        <div>
          <Loader2 size={48} className="lp-spin" style={{ margin: "0 auto" }} aria-hidden="true" />
          <p className="lab wait-lab">{due}</p>
        </div>
      )}
    </Ring>
  );
}

function WaitingForPc({ left }: { left: number }) {
  const checks = useNova().queueAttempt ?? 0;
  return (
    <>
      <WaitRing
        left={left}
        of={CHECK_EVERY_S}
        label={left === 1 ? "second to the next check" : "seconds to the next check"}
        due="Checking now"
      />
      <h1 className="flow-title wait-title">Every Antcloud PC is in use</h1>
      <p className="flow-sub" style={{ textAlign: "center" }}>
        Yours starts by itself as soon as one is free. You can look around the app meanwhile, just
        keep it open.
      </p>
      {checks > 0 && (
        <p className="lab wait-count" aria-live="polite">
          Checked {checks} {checks === 1 ? "time" : "times"} so far
        </p>
      )}
    </>
  );
}

/** The PC was lost by an error, and Antcloud lets go of it before it gives a new one. */
function ClosingLastSession({ left }: { left: number }) {
  return (
    <>
      <WaitRing
        left={left}
        of={LAST_SESSION_S}
        label={left === 1 ? "second at most" : "seconds at most"}
        due="Almost done"
      />
      <h1 className="flow-title wait-title">Closing your last session first</h1>
      <p className="flow-sub" style={{ textAlign: "center" }}>
        It ended with a problem, and Antcloud is still holding it. After that your PC starts by
        itself.
      </p>
    </>
  );
}

/**
 * Launch — one continuous journey. Preflight checks itself, ignites, waits on
 * the ready window, then pairs the stream. One screen, four phases, the gauge
 * holding center the whole way — no route changes to lose the thread.
 */
export function LaunchScreen() {
  const n = useNova();
  const state = n.snapshot.state;
  const visit = useLocation().key;
  const [wished, setWished] = useState(startWished);
  const [wasLive, setWasLive] = useState(false);
  // A wish counts for the visit it opened, also when this page was open already.
  useEffect(() => {
    if (!startWished()) return;
    forgetStartWish();
    setWished(true);
    setWasLive(false);
  }, [visit]);
  if (state !== "Idle" && !wasLive) setWasLive(true);
  // The preflight starts the PC by itself. So it only shows when somebody asked
  // for a start just now, and not once the PC it belonged to is off again.
  const asked = (wished && !wasLive) || startWished() || startAgainPending();
  if (state === "Idle" && !asked) return <Navigate to="/" replace />;

  const phase: Phase | null =
    state === "Idle"
      ? "preflight"
      : state === "Starting" || state === "Booting"
        ? "ignition"
        : state === "Ready"
          ? "ready"
          : state === "Connecting"
            ? "connect"
            : null;

  if (phase == null) {
    const to =
      state === "Streaming"
        ? "/streaming"
        : state === "KeepAlive"
          ? "/keepalive"
          : state === "Cooldown"
            ? "/cooldown"
            : state === "Error"
              ? `/errors/${encodeURIComponent(n.snapshot.error ?? "unknown")}`
              : state === "LoggedOut"
                ? "/login"
                : null;
    return to ? <Navigate to={to} replace /> : null;
  }

  const idx = PHASES.findIndex((p) => p.id === phase);

  return (
    <ScreenShell footer={false}>
      <div className="launch-wrap">
        <div className="launch-page">
          <ol className="launch-rail" aria-label="Steps">
            {PHASES.map((p, i) => (
              <li
                key={p.id}
                className="launch-step"
                aria-current={i === idx ? "step" : undefined}
                data-active={i === idx || undefined}
                data-done={i < idx || undefined}
              >
                <span className="launch-step-dot">
                  {i < idx ? <Check size={13} strokeWidth={2.6} /> : i === idx && phase !== "ready" ? <Loader2 size={13} strokeWidth={2.2} className="lp-spin" /> : i + 1}
                </span>
                <span className="launch-step-name">{p.label}</span>
              </li>
            ))}
          </ol>

          <PendingGame />

          <div className="launch-body" key={phase}>
            {phase === "preflight" && <PreflightPhase />}
            {phase === "ignition" && <IgnitionPhase />}
            {phase === "ready" && <ReadyPhase />}
            {phase === "connect" && <ConnectPhase />}
          </div>
        </div>
      </div>
    </ScreenShell>
  );
}

/* ————————————————————————————— preflight ——————————————————————————————— */

type CheckState = "pending" | "running" | "ok" | "bad" | "unavailable";

const CHECK_DEFS = [
  { id: "client", name: "Stream window", note: "installed on this PC", ms: 420, icon: AppWindow },
  { id: "tunnel", name: "Tunnel", note: "routes around blocked ports", ms: 640, icon: Waypoints },
  { id: "decoder", name: "Video", note: "what this PC can play", ms: 560, icon: Cpu },
  { id: "network", name: "Connection", note: "delay to India", ms: 720, icon: Wifi },
  { id: "disk", name: "Disk", note: "your files on the cloud PC", ms: 500, icon: HardDrive },
  { id: "plan", name: "Plan time", note: "what you have left", ms: 380, icon: Gauge },
] as const;

function PreflightPhase() {
  const nav = useNavigate();
  const n = useNova();
  const mac = usePlatform();
  const device = deviceName(mac);
  const demo = n.demo;
  const preflightOn = n.settings.preflight;
  const [states, setStates] = useState<Record<string, CheckState>>({});
  const ignited = useRef(false);
  const here = useRef(true);
  useEffect(() => {
    here.current = true;
    return () => {
      here.current = false;
    };
  }, []);

  function cancel() {
    const started = ignited.current;
    ignited.current = true;
    here.current = false;
    if (started) {
      void nova.stop().catch((e) => toast.error("Could not cancel", failureText(e, "Check your PC on Home.")));
    }
    nav("/");
  }

  const nightBlocked = n.flags.nightPlan && !n.night.isOpen;
  const maintFull = n.flags.maintenance === "full";
  const leftMinutes = Number.isFinite(n.remaining) ? n.remaining : (n.plan?.leftMinutes ?? 0);

  // Demo only: simulate the checks with timers. Real host checks are derived
  // from host-reported state below — never from synthetic timers.
  useEffect(() => {
    if (!demo || !preflightOn) return;
    let cancelled = false;
    const run = async () => {
      await Promise.resolve();
      if (cancelled) return;
      setStates({});
      for (const c of CHECK_DEFS) {
        if (cancelled) return;
        setStates((s) => ({ ...s, [c.id]: "running" }));
        await new Promise((r) => setTimeout(r, c.ms));
        if (cancelled) return;
        setStates((s) => ({ ...s, [c.id]: "ok" }));
      }
    };
    void run();
    return () => {
      cancelled = true;
    };
  }, [demo, preflightOn]);

  const st = (id: string): CheckState => states[id] ?? "pending";
  const clientVersion = n.client.version?.trim() || "Unknown";
  const clientKnown = clientVersion !== "Unknown";
  const rttMs =
    Number.isFinite(n.machine.rttMs) && n.machine.rttMs > 0 ? Math.round(n.machine.rttMs) : null;
  const capsSummary = [n.caps.hevc ? "HEVC" : null, n.caps.av1 ? "AV1" : null, n.caps.hdr ? "HDR" : null]
    .filter(Boolean)
    .join(", ");

  const hostCheck = (
    id: (typeof CHECK_DEFS)[number]["id"],
  ): { state: CheckState; value?: string; bad?: string } => {
    switch (id) {
      case "client":
        return clientKnown
          ? { state: "ok", value: `v${clientVersion}` }
          : { state: "unavailable" };
      case "tunnel":
      case "disk":
        return { state: "unavailable" };
      case "decoder":
        return n.capsKnown && capsSummary ? { state: "ok", value: capsSummary } : { state: "unavailable" };
      case "network":
        return rttMs != null ? { state: "ok", value: `${rttMs} ms` } : { state: "unavailable" };
      case "plan":
        if (!n.plan) return { state: "unavailable" };
        return leftMinutes <= 0
          ? { state: "bad", bad: "no time left" }
          : { state: "ok", value: fmtDur(leftMinutes) };
    }
  };

  const localNote = (id: (typeof CHECK_DEFS)[number]["id"], note: string) =>
    id === "client"
      ? `installed on ${device}`
      : id === "decoder"
        ? `what ${device} can play`
        : note;
  const checks: Array<(typeof CHECK_DEFS)[number] & { state: CheckState; value?: string; bad?: string }> = CHECK_DEFS.map((c) => {
    if (!demo) return { ...c, ...hostCheck(c.id) };
    return {
      ...c,
      state: st(c.id),
      value:
        c.id === "client"
          ? `v${clientVersion}`
          : c.id === "tunnel"
            ? "connected"
            : c.id === "decoder"
              ? "HEVC, AV1, HDR"
              : c.id === "network"
                ? `${n.machine.rttMs} ms`
                : c.id === "disk"
                  ? "412 GB free"
                  : fmtDur(leftMinutes),
      bad: c.id === "plan" && n.plan && leftMinutes <= 0 ? "no time left" : undefined,
    };
  });
  // A check the app cannot do says nothing to the person waiting, so it is not listed.
  const shownChecks = checks.filter((c) => c.state !== "unavailable");

  const allOk = checks.every((c) => c.state === "ok");
  const anyRunning = checks.some((c) => c.state === "running" || c.state === "pending");
  const anyBad = checks.some((c) => c.state === "bad");
  const noTime = Boolean(n.plan && leftMinutes <= 0);
  const blockers = nightBlocked || noTime;
  // Real hosts never block on checks they cannot verify. Demo keeps its full
  // green run; preflight off skips checks (real blockers still apply).
  const readyToIgnite =
    !blockers && (preflightOn ? (demo ? allOk && !anyRunning : !anyBad) : true);

  // Checks pass → ignite on their own. The ref guards against rerenders and
  // simultaneous effects firing a second start.
  useEffect(() => {
    if (n.snapshot.state !== "Idle" || !readyToIgnite || ignited.current) return;
    ignited.current = true;
    void Promise.resolve(nova.start({ settings: n.settings, keepAlive: false })).then(() => {
      // Refused, and a message already said why. Nothing more happens here.
      if (here.current && nova.state?.snapshot?.state === "Idle") nav("/", { replace: true });
    });
  }, [n.snapshot.state, readyToIgnite, n.settings, nav]);

  return (
    <div style={{ width: 640 }}>
      <h1 className="flow-title">{blockers ? "Your PC can't start yet" : "Starting your PC"}</h1>
      {!blockers && (
        <p className="flow-sub">
          {preflightOn
            ? "A quick check, then it starts by itself. Nothing to press."
            : "The check before starting is turned off."}
        </p>
      )}

      {preflightOn && shownChecks.length > 0 && (
        <div className="lp-checks">
          {shownChecks.map((c, i) => (
            <div
              className="lp-check"
              key={c.id}
              data-ok={c.state === "ok" || undefined}
              data-bad={c.state === "bad" || undefined}
              style={{ animationDelay: `${i * 55}ms` }}
            >
              <span className="lp-ico">
                <c.icon size={15} strokeWidth={1.8} />
              </span>
              <span className="lp-name">{c.name}</span>
              <span className="lp-note">{localNote(c.id, c.note)}</span>
              <span
                className="lp-state"
                data-ok={c.state === "ok" || undefined}
                data-bad={c.state === "bad" || undefined}
              >
                {c.state === "pending" && "—"}
                {c.state === "running" && (
                  <>
                    <Loader2 size={13} strokeWidth={2.2} className="lp-spin" /> checking…
                  </>
                )}
                {c.state === "ok" && (
                  <>
                    <Check size={13} strokeWidth={2.4} /> {c.value}
                  </>
                )}
                {c.state === "bad" && (
                  <>
                    <TriangleAlert size={13} strokeWidth={2.2} /> {c.bad ?? "failed"}
                  </>
                )}
              </span>
              {c.state === "bad" && c.id === "plan" && (
                <button type="button" className="lp-fix" onClick={() => nav("/settings?section=account")}>
                  View plan
                </button>
              )}
            </div>
          ))}
        </div>
      )}

      <div className="lp-ka lp-leave">
        <span className="lp-leave-title">When I leave the stream</span>
        <LeaveChoice />
      </div>

      <div className="ready-chips" style={{ justifyContent: "flex-start", marginTop: 20 }}>
        <Chip tone="outline">
          <Dot tone={n.plan?.isPaid ? "mint" : "quiet"} />
          {n.plan?.planName ?? "No plan"}
        </Chip>
        <Chip tone="outline">
          <span className="mono">{fmtDur(Number.isFinite(n.remaining) ? n.remaining : (n.plan?.leftMinutes ?? 0))}</span> left
        </Chip>
        <Chip tone="outline">{streamLine(n.settings)}</Chip>
      </div>

      {readyToIgnite && (
        <p className="flow-sub" style={{ color: "var(--mint)", marginTop: 16 }}>
          All good, starting now.
        </p>
      )}
      {nightBlocked && (
        <p className="flow-warnline">
          Night plans start at 00:30. Yours opens {n.night.nextOpen ?? "at 00:30"}.
        </p>
      )}
      {noTime && resetText(n.resetAt) && (
        <p className="flow-warnline">
          {resetText(n.resetAt)}.
        </p>
      )}
      {maintFull && (
        <p className="flow-warnline">
          Antcloud says India is in maintenance, so this may not work.
        </p>
      )}

      <div className="boot-actions">
        <Btn variant="quiet" className="btn-lg" onClick={cancel}>
          Cancel
        </Btn>
        <Btn variant="ghost" onClick={() => nav("/stream-settings")}>
          Stream settings
        </Btn>
      </div>
    </div>
  );
}
/* ————————————————————————————— ignition ——————————————————————————————— */

function IgnitionPhase() {
  const nav = useNavigate();
  const n = useNova();
  const queued = inQueue(n.queuePosition);
  const waitingCapacity = n.queuePosition === -1;
  const nextCheck = useSecondsToNextCheck();
  const closingLast = n.snapshot.state === "Starting" && n.cooldownSecLeft != null;
  const booting = n.snapshot.state === "Booting";
  const bootSec = useSecondsSince(booting ? (n.phaseSince ?? null) : null);
  const slowBoot = bootSec >= SLOW_BOOT_S;

  return (
    <div className="boot-col nova-rise" style={{ width: 620 }}>
      {closingLast ? (
        <ClosingLastSession left={Math.ceil(n.cooldownSecLeft ?? 0)} />
      ) : waitingCapacity ? (
        <WaitingForPc left={nextCheck} />
      ) : queued ? (
        <>
          <Ring frac={1 - (n.queueEtaSec ?? 0) / 12} size={300} warn>
            <div style={{ textAlign: "center" }}>
              <div className="ready-count" style={{ fontSize: 52 }}>
                <Odometer value={n.queuePosition ?? 0} />
              </div>
              <p className="lab" style={{ marginTop: 8 }}>
                your place in line
              </p>
            </div>
          </Ring>
          <h1 className="flow-title wait-title">Every Antcloud PC is in use</h1>
          <p className="flow-sub" style={{ textAlign: "center" }}>
            You are number <span className="mono">{n.queuePosition}</span> in line. Your PC starts by
            itself when it is your turn.
          </p>
        </>
      ) : (
        <>
          <MachineRing lit={Math.min(n.bootStep, 4)} warn={n.snapshot.state === "Starting"} />
          <h1 className="flow-title" style={{ marginTop: 6, textAlign: "center" }}>
            {n.snapshot.state === "Starting"
              ? "Asking for a PC"
              : BOOT_STEPS[Math.min(n.bootStep, 3)].doing}
          </h1>
          <StepList steps={BOOT_STEPS} active={n.bootStep} />
          {booting && <BootTime sec={bootSec} slow={slowBoot} />}
        </>
      )}

      <div className="boot-actions">
        {waitingCapacity && (
          <Btn
            variant="primary"
            disabled={nextCheck === 0}
            onClick={() => void nova.start({ settings: n.settings, keepAlive: false })}
          >
            Check now
          </Btn>
        )}
        {slowBoot && (
          <Btn variant="primary" onClick={() => void requestStartOver()}>
            Start over
          </Btn>
        )}
        <Btn variant="warn" onClick={() => void requestStop()}>
          {queued || waitingCapacity ? "Stop waiting" : "Cancel"}
        </Btn>
      </div>
    </div>
  );
}

/** Most PCs are ready within a minute. A stuck one ends as "vmissue" after six. */
const SLOW_BOOT_S = 120;

/** Whole seconds since a moment; ticks only while there is one. */
function useSecondsSince(since: number | null): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (since == null) return;
    setNow(Date.now());
    return whileShown(() => setNow(Date.now()), 1000);
  }, [since]);
  return since == null ? 0 : Math.max(0, Math.floor((now - since) / 1000));
}

function BootTime({ sec, slow }: { sec: number; slow: boolean }) {
  return (
    <div className="boot-time">
      <p className="boot-time-line">
        <span className="mono">
          {Math.floor(sec / 60)}:{String(sec % 60).padStart(2, "0")}
        </span>
        {slow ? " so far" : " so far, usually about a minute"}
      </p>
      {slow && (
        <p className="boot-time-slow" role="status">
          This start is taking longer than usual and may be stuck. Starting over gets you a different PC.
        </p>
      )}
    </div>
  );
}

function StepList({
  steps,
  active,
  icons,
}: {
  steps: readonly { doing: string; done: string }[];
  active: number;
  icons?: ReactNode[];
}) {
  return (
    <ul className="boot-lines" aria-live="polite">
      {steps.map((s, i) => (
        <li
          key={s.doing}
          className="boot-line"
          data-active={i === active || undefined}
          data-done={i < active || undefined}
        >
          <span className="bl-ico" aria-hidden="true">
            {i < active ? (
              <Check size={13} strokeWidth={2.6} color="var(--mint)" />
            ) : i === active ? (
              <Loader2 size={13} strokeWidth={2.2} color="var(--amber)" className="lp-spin" />
            ) : (
              <Circle size={9} strokeWidth={2} color="var(--ink-4)" />
            )}
          </span>
          {i < active ? s.done : s.doing}
        </li>
      ))}
    </ul>
  );
}

/* ————————————————————————————— ready ——————————————————————————————— */

type RecommendedPreset = Extract<StreamPreset, "LowLatency" | "Balanced">;

const PROFILE_SPEC: Record<RecommendedPreset, string> = {
  LowLatency: "1080p, 120 fps, 30 Mbps",
  Balanced: "1080p, 60 fps, 20 Mbps",
};

export interface ProfileRecommendation {
  preset: RecommendedPreset;
  spec: string;
  reason: string;
}

/**
 * Pre-connection advice from the measured link plus host limits.
 *
 * LowLatency asks for 120 fps, so it is only offered when the RTT is known to
 * be good (≤ 30 ms) and the host hasn't reported a cap below 120 fps. A slow
 * link, an unmeasured RTT, or a 60 fps host all fall back to Balanced.
 */
export function recommendConnectionProfile(input: {
  rttMs: number;
  capsKnown: boolean;
  caps: Pick<HostCaps, "maxFps">;
}): ProfileRecommendation {
  const { rttMs, capsKnown, caps } = input;
  const rttKnown = Number.isFinite(rttMs) && rttMs > 0;
  const rtt = rttKnown ? Math.round(rttMs) : null;
  const hostCanDo120 = !capsKnown || caps.maxFps >= 120;

  if (rtt != null && rttMs <= 30 && hostCanDo120) {
    return {
      preset: "LowLatency",
      spec: PROFILE_SPEC.LowLatency,
      reason: `Your delay is ${rtt} ms, so 120 fps feels quick`,
    };
  }

  let reason: string;
  if (rtt == null) {
    reason = "Your delay is not measured yet, so 60 fps is the safe choice";
  } else if (rttMs > 30) {
    reason = `Your delay is ${rtt} ms, so 60 fps stays steadier`;
  } else if (capsKnown && caps.maxFps > 0) {
    reason = `Your PC goes up to ${caps.maxFps} fps, so Balanced fits best`;
  } else {
    reason = `Your delay is ${rtt} ms, and 60 fps stays steady`;
  }

  return { preset: "Balanced", spec: PROFILE_SPEC.Balanced, reason };
}

/** Set to the session key whose suggestion was put aside with "Keep mine". */
let profileDismissedFor: string | null | undefined;

/** Ready-screen offer: one measured recommendation, never applied on its own. */
function ReadyProfilePanel() {
  const n = useNova();
  const sessionKey = n.snapshot.onSince ?? null;
  const [, redraw] = useState(0);
  const [applying, setApplying] = useState(false);
  const [failed, setFailed] = useState(false);
  const alive = useRef(true);
  const busy = useRef(false);

  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);

  // Advice needs a measurement, and nobody who set their own values asked for it.
  if (
    !n.settings.recommendProfile ||
    profileDismissedFor === sessionKey ||
    !rttKnown(n.machine.rttMs) ||
    n.settings.preset === "Custom"
  )
    return null;

  const rec = recommendConnectionProfile({
    rttMs: n.machine.rttMs,
    capsKnown: n.capsKnown,
    caps: n.caps,
  });
  const using = n.settings.preset === rec.preset;
  const name = presetLabel(rec.preset);

  const apply = async () => {
    if (busy.current || using) return;
    busy.current = true;
    setApplying(true);
    setFailed(false);
    try {
      const ok = Boolean(await nova.applyPreset(rec.preset));
      if (!alive.current) return;
      if (ok) {
        toast.ok(`${name} is on`, rec.spec);
      } else {
        setFailed(true);
        toast.error(`${name} was not applied`, "Your current settings are still in use.");
      }
    } catch {
      if (!alive.current) return;
      setFailed(true);
      toast.error(`${name} was not applied`, "Your current settings are still in use.");
    } finally {
      busy.current = false;
      if (alive.current) setApplying(false);
    }
  };

  return (
    <section className="ready-rec" aria-label="Suggested settings">
      <div className="ready-rec-main">
        <p className="ready-rec-name">Suggested: {rec.spec}</p>
        <p className="ready-rec-reason">{rec.reason}.</p>
      </div>
      <div className="ready-rec-side">
        {using && (
          <span className="ready-rec-ok">
            <Check size={14} strokeWidth={2.4} aria-hidden="true" /> Using the suggested settings
          </span>
        )}
        {failed && !using && (
          <span className="ready-rec-reason" role="alert" style={{ color: "var(--amber)" }}>
            Couldn't apply {name}. Your settings are unchanged.
          </span>
        )}
        <div className="ready-rec-actions">
          {!using && (
            <Btn
              variant="quiet"
              className="btn-sm"
              onClick={() => void apply()}
              disabled={applying}
              aria-busy={applying || undefined}
            >
              {applying ? "Applying…" : "Use these"}
            </Btn>
          )}
          <Btn
            variant="ghost"
            className="btn-sm"
            onClick={() => {
              profileDismissedFor = sessionKey;
              redraw((value) => value + 1);
            }}
          >
            Keep mine
          </Btn>
        </div>
      </div>
    </section>
  );
}
function ReadyPhase() {
  const nav = useNavigate();
  const n = useNova();
  const reconnect = Boolean(n.snapshot.reconnectOffered);
  const demo = n.demo;
  const left = n.readySecLeft ?? READY_WINDOW_S;
  const frac = demo ? left / READY_WINDOW_S : 1;
  const warn = demo && left <= 10;

  const [connecting, setConnecting] = useState(false);
  const [failed, setFailed] = useState(false);
  const alive = useRef(true);
  const busy = useRef(false);

  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);

  const connect = async () => {
    if (busy.current) return;
    busy.current = true;
    setConnecting(true);
    setFailed(false);
    try {
      await nova.connect(n.settings);
    } catch {
      if (!alive.current) return;
      setFailed(true);
      toast.error("Couldn't connect", "Your PC is still on. Try again.");
    } finally {
      busy.current = false;
      if (alive.current) setConnecting(false);
    }
  };

  return (
    <div className="ready-col nova-rise">
      <Ring frac={frac} size={demo ? 190 : 120} stroke={6} warn={warn}>
        <div style={{ textAlign: "center" }}>
          {demo ? (
            <>
              <div className="ready-count" style={{ fontSize: 48, color: warn ? "var(--amber)" : "var(--ink)" }}>
                <Odometer value={Math.ceil(left)} />
              </div>
              <p className="lab" style={{ marginTop: 10 }}>
                {Math.ceil(left) === 1 ? "second left" : "seconds left"}
              </p>
            </>
          ) : (
            <Check size={34} strokeWidth={1.8} color="var(--mint)" aria-hidden="true" />
          )}
        </div>
      </Ring>

      <h1 className="flow-title" style={{ marginTop: 18, textAlign: "center" }}>
        {reconnect ? "Your PC is already running" : "Your PC is ready"}
      </h1>
      <p className="flow-sub" style={{ textAlign: "center", maxWidth: 480 }}>
        {reconnect
          ? "Choose the picture you want, then connect."
          : "Connect to open it. If you don't, it turns itself off after a short while to save your plan time."}
      </p>
      {reconnect && (
        <p className="flow-warnline" style={{ textAlign: "center" }}>
          Connecting here may disconnect another device that is streaming it.
          To stop it, connect first, or stop it on that device.
        </p>
      )}

      <StreamChoice />

      {reconnect && failed && (
        <p className="flow-warnline" role="alert">
          Couldn't connect. Try again.
        </p>
      )}

      <div className="ready-actions">
        <Btn
          variant="primary"
          className="btn-lg"
          onClick={() => void connect()}
          disabled={connecting}
          aria-busy={connecting || undefined}
        >
          {reconnect ? <Link2 size={16} strokeWidth={2.2} /> : <Play size={16} strokeWidth={2.2} />}
          {connecting ? "Connecting…" : "Connect"}
        </Btn>
        <Btn variant="quiet" className="btn-lg" onClick={() => nav("/stream-settings")}>
          <SlidersHorizontal size={15} strokeWidth={2} /> More settings
        </Btn>
        <Btn variant="warn" className="btn-lg" onClick={() => void requestStop()}>
          <Power size={15} strokeWidth={2} /> Stop PC
        </Btn>
      </div>

      <ReadyProfilePanel />

      <div className="ready-ka">
        <Btn variant="ghost" onClick={() => void nova.enableKeepAlive(n.settings)}>
          Keep PC on without opening the stream
        </Btn>
      </div>
    </div>
  );
}

/* ————————————————————————————— connect ——————————————————————————————— */

const CONNECT_ICONS = [Radar, ArrowLeftRight, Link2, MonitorPlay];

function ConnectPhase() {
  const n = useNova();
  const stage = n.connectStage;
  const timed = stage != null;
  const step = stage ?? 0;

  return (
    <div className="boot-col nova-rise" style={{ width: 620 }}>
      <MachineRing lit={timed ? step : Math.min(n.bootStep, 4)} />
      <h1 className="flow-title" style={{ marginTop: 6, textAlign: "center" }}>
        {timed
          ? step >= 4
            ? "Opening the stream"
            : CONNECT_STAGES[Math.min(step, 3)].doing
          : "Connecting to your PC"}
      </h1>

      {timed ? (
        <ul className="boot-lines" aria-live="polite">
          {CONNECT_STAGES.map((s, i) => {
            const Icon = CONNECT_ICONS[i];
            return (
              <li
                key={s.doing}
                className="boot-line"
                data-active={i === step || undefined}
                data-done={i < step || undefined}
              >
                <span className="bl-ico" aria-hidden="true">
                  {i < step ? (
                    <Check size={13} strokeWidth={2.6} color="var(--mint)" />
                  ) : i === step ? (
                    <Loader2 size={13} strokeWidth={2.2} color="var(--amber)" className="lp-spin" />
                  ) : (
                    <Icon size={13} strokeWidth={1.8} color="var(--ink-4)" />
                  )}
                </span>
                {i < step ? s.done : s.doing}
              </li>
            );
          })}
        </ul>
      ) : (
        <p className="flow-sub" style={{ textAlign: "center", maxWidth: 430 }} aria-live="polite">
          This usually takes a few seconds. The stream opens in its own window.
        </p>
      )}

      <div className="boot-actions">
        <Btn variant="warn" onClick={() => void requestStop()}>
          Cancel
        </Btn>
      </div>
    </div>
  );
}
