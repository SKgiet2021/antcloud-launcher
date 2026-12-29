"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import "../../../styles/screens/pages.css";
import "../../../styles/screens/speedtest.css";
import { useNova, nova } from "@/lib/nova/useNova";
import { fmtFull } from "@/lib/nova/format";
import { whileShown } from "@/lib/nova/onScreen";
import { ScreenShell, Btn } from "../ui";
import type {
  SpeedTestProgress,
  SpeedTestResult,
  SpeedTestSuggestion,
} from "@/bridge/types";
import type { StreamResolution } from "@/lib/nova/types";

/**
 * Link check: one large download gauge is the hero, beside it the plain
 * recommendation with Apply, and underneath a compact row for ping, jitter,
 * loss and upload. Ping samples Antcloud's socket host; speed samples
 * Cloudflare. Only one number is loud at a time: the live leg while running,
 * or the recommendation once the run finishes.
 */

/* ---------------- gauge geometry ---------------- */
export const GAUGE_SIZE = 340;
export const GAUGE_C = GAUGE_SIZE / 2;
export const GAUGE_R = 132;
export const GAUGE_START = 225;
export const GAUGE_SPAN = 270;
export const DOWNLOAD_MAX_MBPS = 100;

const rad = (d: number) => (d * Math.PI) / 180;
const n2 = (x: number) => x.toFixed(2);

export const gaugeAt = (deg: number, r: number, c = GAUGE_C) => ({
  x: c + r * Math.cos(rad(deg)),
  y: c - r * Math.sin(rad(deg)),
});

/** The one sqrt mapping from a reading to 0..1 shared by arc, ticks and needle. */
export function gaugeNorm(value: number, max: number): number {
  const top = Math.sqrt(Math.max(0, max));
  if (!(top > 0)) return 0;
  return Math.min(1, Math.sqrt(Math.max(0, value)) / top);
}

export function gaugeAngle(value: number, max: number): number {
  return GAUGE_START - GAUGE_SPAN * gaugeNorm(value, max);
}

/** Arc between two values on the same mapping as ticks and needle. */
export function gaugeArc(v1: number, v2: number, r: number, max: number): string {
  const a = gaugeAt(gaugeAngle(v1, max), r);
  const b = gaugeAt(gaugeAngle(v2, max), r);
  const span = Math.abs(gaugeNorm(v2, max) - gaugeNorm(v1, max)) * GAUGE_SPAN;
  const large = span > 180 ? 1 : 0;
  return `M ${n2(a.x)} ${n2(a.y)} A ${r} ${r} 0 ${large} 1 ${n2(b.x)} ${n2(b.y)}`;
}

const TICKS = [0, 5, 10, 25, 50, 100];

type Tone = "mint" | "amber" | "danger";

function toneForDownload(v: number | null): Tone | "idle" {
  if (v == null) return "idle";
  return v >= 50 ? "mint" : v >= 20 ? "amber" : "danger";
}

function reading(v: number | null | undefined): string {
  if (v == null) return "\u2014";
  if (v === 0) return "0";
  return v < 10 ? v.toFixed(1) : String(Math.round(v));
}

function DownloadGauge({
  value,
  live = false,
  quiet = false,
}: {
  value: number | null;
  live?: boolean;
  quiet?: boolean;
}) {
  const tone = toneForDownload(value);
  const clamped = value == null ? null : Math.min(value, DOWNLOAD_MAX_MBPS);
  const angle = clamped == null ? null : gaugeAngle(clamped, DOWNLOAD_MAX_MBPS);
  const needleOut = angle == null ? null : gaugeAt(angle, GAUGE_R + 16);
  const needleIn = angle == null ? null : gaugeAt(angle, GAUGE_R - 16);
  const display = reading(value);

  return (
    <figure
      className="st-gauge"
      data-tone={tone}
      data-live={live || undefined}
      data-quiet={quiet || undefined}
    >
      <svg
        viewBox={`0 0 ${GAUGE_SIZE} ${GAUGE_SIZE}`}
        className="st-gauge-svg"
        role="img"
        aria-label={`Download: ${value == null ? "not measured" : `${display} Mbps`}`}
      >
        <path
          className="st-track"
          d={gaugeArc(0, DOWNLOAD_MAX_MBPS, GAUGE_R, DOWNLOAD_MAX_MBPS)}
        />

        {clamped != null && clamped > 0 && (
          <path
            className={`st-fill st-fill-${tone}`}
            d={gaugeArc(0, clamped, GAUGE_R, DOWNLOAD_MAX_MBPS)}
          />
        )}

        {TICKS.map((t) => {
          const a = gaugeAngle(t, DOWNLOAD_MAX_MBPS);
          const p1 = gaugeAt(a, GAUGE_R - 12);
          const p2 = gaugeAt(a, GAUGE_R - 6);
          const lp = gaugeAt(a, GAUGE_R - 28);
          return (
            <g key={t} data-tick={t}>
              <line
                className="st-tick"
                x1={n2(p1.x)}
                y1={n2(p1.y)}
                x2={n2(p2.x)}
                y2={n2(p2.y)}
              />
              {t > 0 && (
                <text
                  className="st-tick-label"
                  x={n2(lp.x)}
                  y={n2(lp.y + 3)}
                  textAnchor="middle"
                >
                  {t}
                </text>
              )}
            </g>
          );
        })}

        {needleOut && needleIn && (
          <line
            className="st-needle"
            x1={n2(needleIn.x)}
            y1={n2(needleIn.y)}
            x2={n2(needleOut.x)}
            y2={n2(needleOut.y)}
          />
        )}

        <circle className="st-pivot" cx={GAUGE_C} cy={GAUGE_C} r={4} />
      </svg>

      <figcaption className="st-gauge-cap">
        <span className="st-gauge-lab">Download</span>
        <span className="st-gauge-readout mono">
          {display}
          <span className="st-gauge-unit">Mbps</span>
        </span>
      </figcaption>
    </figure>
  );
}

/* ---------------- recommendation copy ---------------- */

type HostSuggestion = SpeedTestSuggestion & { exceedsLine?: boolean };

interface VerdictView {
  label: string;
  tone: Tone;
  line: string;
}

export function suggestionHeadline(s: HostSuggestion | null): string | null {
  if (!s) return null;
  return `Stream at ${s.resolution}p, ${s.fps} fps, ${Math.round(s.bitrateKbps / 1000)} Mbps`;
}

export function verdictView(
  verdict: string | null | undefined,
  s: HostSuggestion | null,
): VerdictView {
  const target = s ? `${s.resolution}p at ${s.fps} fps` : "this setting";
  switch (verdict) {
    case "excellent":
      return {
        label: "Excellent",
        tone: "mint",
        line: `Fast and steady. ${target} will look clean.`,
      };
    case "good":
      return {
        label: "Good",
        tone: "mint",
        line: s ? `Comfortable for ${target}.` : "Comfortable for streaming.",
      };
    case "slow":
      return {
        label: "Slow",
        tone: "amber",
        line: s
          ? `Enough to stream. ${target} keeps it smooth.`
          : "Enough to stream at a lower setting.",
      };
    case "jittery":
      return {
        label: "Uneven",
        tone: "amber",
        line: s
          ? `Speed is fine; the delay keeps moving. ${target} is the safer cap.`
          : "Speed is fine; the delay keeps moving.",
      };
    case "weak-upload":
      return {
        label: "Weak upload",
        tone: "amber",
        line: s
          ? `Video is fine at ${target}, but input will feel heavy.`
          : "Video is fine, but input will feel heavy.",
      };
    case "unstable":
      return {
        label: "Unstable",
        tone: "danger",
        line: "Some of the data gets lost on the way, so a stream will stall at any quality.",
      };
    case "unreachable":
      return {
        label: "No answer",
        tone: "danger",
        line: "Antcloud's servers could not be reached.",
      };
    case "incomplete":
      return {
        label: "Not finished",
        tone: "amber",
        line: "Download could not be measured. The ping is still right.",
      };
    case "below-minimum":
      return {
        label: "Too slow",
        tone: "amber",
        line: s
          ? `Your connection may not hold ${Math.round(s.bitrateKbps / 1000)} Mbps, so the stream will likely stutter.`
          : "Your connection may not hold even the lowest setting.",
      };
    default:
      return s
        ? { label: "Good", tone: "mint", line: `Comfortable for ${target}.` }
        : { label: "Not measured", tone: "mint", line: "Run the test to see what to expect." };
  }
}

function liveMbps(detail: string | null | undefined): number | null {
  if (!detail) return null;
  const match = detail.match(/\b([\d.]+)\s*Mbps\b/);
  if (!match) return null;
  const value = Number(match[1]);
  return Number.isFinite(value) ? value : null;
}

function stageLabel(stage: string | undefined): string {
  switch (stage) {
    case "latency":
      return "Measuring ping";
    case "download":
      return "Measuring download";
    case "upload":
      return "Measuring upload";
    case "done":
      return "Finishing";
    default:
      return "Starting";
  }
}

function resolutionValue(res: string): StreamResolution {
  if (res === "720") return "P720";
  if (res === "1080") return "P1080";
  return "Custom";
}

function Metric({
  label,
  value,
  unit,
  active = false,
  quiet = false,
  note,
}: {
  label: string;
  value: string;
  unit: string;
  active?: boolean;
  quiet?: boolean;
  note?: string;
}) {
  const measured = value !== "\u2014";
  return (
    <div
      className="st-metric"
      role="listitem"
      data-active={active || undefined}
      data-quiet={quiet || undefined}
      aria-label={`${label}${active ? " measuring" : ""}`}
    >
      <span className="st-metric-lab">{label}</span>
      <span className="st-metric-value mono">
        {value}
        {measured && <span className="st-metric-unit">{unit}</span>}
      </span>
      {note && <span className="st-metric-note">{note}</span>}
    </div>
  );
}

export function SpeedtestScreen() {
  const n = useNova();
  const [result, setResult] = useState<SpeedTestResult | null>(null);
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState<SpeedTestProgress | null>(null);
  const [elapsed, setElapsed] = useState(0);
  const [refused, setRefused] = useState(false);
  const [applyState, setApplyState] = useState<"idle" | "saving" | "saved" | "error">("idle");
  const startedAt = useRef<number | null>(null);
  const runId = useRef(0);
  const activeRun = useRef(false);

  const sessionState = n.snapshot?.state;
  const streamBusy =
    sessionState === "Connecting" || sessionState === "Streaming" || sessionState === "KeepAlive";
  const busyRef = useRef(streamBusy);
  busyRef.current = streamBusy;

  useEffect(() => {
    let live = true;
    void Promise.resolve(nova.lastSpeedTest()).then((r) => {
      if (
        live &&
        runId.current === 0 &&
        r &&
        (r.latencyMs != null || r.downloadMbps != null || r.error || r.verdict)
      ) {
        setResult(r);
      }
    });
    return () => {
      live = false;
    };
  }, []);

  // Leaving the screen cancels a run that is still going.
  useEffect(
    () => () => {
      if (activeRun.current) {
        runId.current += 1;
        activeRun.current = false;
        nova.cancelSpeedTest();
      }
    },
    [],
  );

  useEffect(() => {
    if (!running) return;
    return whileShown(() => {
      if (startedAt.current) setElapsed((Date.now() - startedAt.current) / 1000);
    }, 250);
  }, [running]);

  const run = useCallback(async () => {
    if (running) return;
    if (activeRun.current) return;
    if (busyRef.current) {
      setRefused(true);
      return;
    }
    setRefused(false);
    setApplyState("idle");
    const id = ++runId.current;
    activeRun.current = true;
    setRunning(true);
    setProgress({ stage: "latency", fraction: 0, detail: "warming up" });
    setElapsed(0);
    startedAt.current = Date.now();
    try {
      const r = await nova.runSpeedTest((p) => {
        if (runId.current === id && activeRun.current) setProgress(p);
      });
      if (runId.current !== id || !activeRun.current) return;
      if (r) setResult(r);
    } catch {
      if (runId.current === id) {
        setResult({ verdict: "unreachable", error: "The speed test could not be completed." });
      }
    } finally {
      if (runId.current === id) {
        activeRun.current = false;
        setRunning(false);
        setProgress(null);
        startedAt.current = null;
      }
    }
  }, [running]);

  const cancel = useCallback(() => {
    runId.current += 1;
    activeRun.current = false;
    nova.cancelSpeedTest();
    setRunning(false);
    setProgress(null);
    startedAt.current = null;
    setElapsed(0);
  }, []);

  const s = (result?.suggested as HostSuggestion | null | undefined) ?? null;
  const verdict = verdictView(result?.verdict, s);
  const verdictKey = result?.verdict ?? null;
  const belowMinimum = verdictKey === "below-minimum" || s?.exceedsLine === true;
  const showRecommendation =
    Boolean(s) && verdictKey !== "unreachable" && verdictKey !== "incomplete";
  const pct = progress ? Math.round(Math.max(0, Math.min(1, progress.fraction)) * 100) : 0;
  const stage = progress?.stage;
  const parsedLive = liveMbps(progress?.detail);
  const gaugeValue = running
    ? stage === "download"
      ? parsedLive
      : null
    : result?.downloadMbps ?? null;
  const activeStage = running ? stage : null;

  const apply = useCallback(async () => {
    if (!s) return;
    const patch = {
      preset: "Custom" as const,
      resolution: resolutionValue(s.resolution),
      fps: s.fps,
      bitrateKbps: s.bitrateKbps,
    };
    setApplyState("saving");
    try {
      const ok = await nova.setSettings(patch);
      setApplyState(ok ? "saved" : "error");
    } catch {
      setApplyState("error");
    }
  }, [s]);

  return (
    <ScreenShell>
      <div className="page-body nova-scroll">
        <div className="st-wrap">
          <div className="page-head">
            <h1 className="page-title">Speed test</h1>
            <div className="page-actions">
              {running ? (
                <Btn variant="primary" className="btn-sm" onClick={cancel}>
                  Cancel
                </Btn>
              ) : (
                <Btn
                  variant={showRecommendation ? "quiet" : "primary"}
                  className="btn-sm"
                  onClick={() => void run()}
                >
                  {result ? "Test again" : "Start test"}
                </Btn>
              )}
            </div>
          </div>

          <div className="st-subhead">
            <p className="page-note st-source">
              Ping goes to Antcloud's server; speed goes to Cloudflare.
            </p>
            <p className="page-note st-budget">
              Usually about 20 seconds, up to 64 seconds on a bad connection.
            </p>
          </div>

          {streamBusy && !running && (
            <p className="st-blocked" role={refused ? "alert" : "status"} aria-live="polite">
              {refused
                ? "Not started. Close the stream first, then test."
                : "You can't test while a stream is open, because the two would slow each other down."}
            </p>
          )}

          <section className="st-hero" aria-label="Download and recommendation">
            <div className="st-hero-gauge">
              <DownloadGauge
                value={gaugeValue}
                live={running && stage === "download"}
                quiet={running && stage !== "download"}
              />
            </div>

            <div className="st-hero-panel">
              {running && (
                <div className="st-live" aria-live="polite" data-stage={stage}>
                  <p className="st-live-stage">{stageLabel(stage)}</p>
                  <p className="st-live-detail mono">{progress?.detail ?? "\u2026"}</p>
                  <div
                    className="st-progress"
                    role="progressbar"
                    aria-label={`${stageLabel(stage)} ${pct}%`}
                    aria-valuemin={0}
                    aria-valuemax={100}
                    aria-valuenow={pct}
                  >
                    <span style={{ width: `${pct}%` }} />
                  </div>
                  <p className="st-live-meta mono">{elapsed.toFixed(0)} s so far</p>
                </div>
              )}

              {!running && result && (
                <div className="st-result">
                  <div className="st-verdict" data-tone={verdict.tone}>
                    <span className="st-verdict-lab">{verdict.label}</span>
                    <p className="st-verdict-line">{verdict.line}</p>
                  </div>

                  {showRecommendation && s && (
                    <div className="st-recommend" data-warn={belowMinimum || undefined}>
                      <p className="st-recommend-lab">
                        {belowMinimum ? "Lowest setting there is" : "Best setting for you"}
                      </p>
                      <p className="st-recommend-line">{suggestionHeadline(s)}</p>
                      <p className="st-recommend-note">
                        {s.thinUpload
                          ? "Your upload is under 2 Mbps, so mouse clicks may feel slow."
                          : "Only download matters for the picture. Upload also carries your mouse, keyboard and microphone."}
                      </p>
                      <div className="st-apply-row">
                        <Btn
                          variant="primary"
                          className="btn-sm"
                          disabled={applyState === "saving"}
                          onClick={() => void apply()}
                        >
                          {applyState === "saving" ? "Saving…" : "Use this setting"}
                        </Btn>
                        {applyState === "saved" && (
                          <span className="st-apply-ok" role="status">
                            Saved. Your next stream uses it.
                          </span>
                        )}
                        {applyState === "error" && (
                          <span className="st-apply-err" role="alert">
                            Couldn&apos;t save it. Try again.
                          </span>
                        )}
                      </div>
                    </div>
                  )}

                  {result.error && <p className="st-hint st-hint-danger">{result.error}</p>}

                  {result.downloadError && !result.error && (
                    <p className="st-hint">
                      Download could not be measured ({result.downloadError}). The ping is still
                      right.
                    </p>
                  )}

                  {result.uploadError && !result.error && (
                    <p className="st-hint">
                      Upload could not be measured ({result.uploadError}).
                      {!result.downloadError &&
                        " Only download matters for the picture, so the setting above still fits."}
                    </p>
                  )}
                </div>
              )}

              {!running && !result && (
                <div className="st-empty">
                  <h2 className="st-empty-title">See what this connection can stream.</h2>
                  <p className="st-empty-copy">
                    The test tells you which resolution, frame rate and quality fit it best.
                    {sessionState === "Idle"
                      ? " Your cloud PC stays off and no plan time is used."
                      : ""}
                  </p>
                </div>
              )}
            </div>
          </section>

          <div className="st-metrics" role="list" aria-label="Link measurements">
            <Metric
              label="Ping"
              value={reading(result?.latencyMs)}
              unit="ms"
              active={activeStage === "latency"}
              quiet={running && activeStage !== "latency"}
            />
            <Metric
              label="Ping changes by"
              value={reading(result?.jitterMs)}
              unit="ms"
              quiet={running}
            />
            <Metric
              label="Lost data"
              value={reading(result?.lossPercent)}
              unit="%"
              quiet={running}
            />
            <Metric
              label="Upload"
              value={reading(result?.uploadMbps)}
              unit="Mbps"
              active={activeStage === "upload"}
              quiet={running && activeStage !== "upload"}
              note={result?.uploadError ? "not measured" : undefined}
            />
          </div>

          {result?.completedAt && !running && (
            <p className="page-note st-stamp">Last tested {fmtFull(new Date(result.completedAt))}</p>
          )}
        </div>
      </div>
    </ScreenShell>
  );
}
