import type { EndReason, PlanSnapshot, SessionRecord } from "./types";

/** "Ethernet" → "Ethernet's Gaming RIG"; falls back to the host name, then a
 *  neutral label rather than showing "Unknown" in the header. */
export function rigLabel(
  plan: Pick<PlanSnapshot, "accountName"> | null | undefined,
  machineName: string,
): string {
  const owner = plan?.accountName?.trim();
  if (owner) {
    const suffix = /[sS]$/.test(owner) ? "'" : "'s";
    return `${owner}${suffix} Gaming RIG`;
  }
  return machineName && machineName !== "Unknown" ? machineName : "Your Gaming RIG";
}

const int = new Intl.NumberFormat("en-GB");
const weekday = new Intl.DateTimeFormat("en-GB", { weekday: "short" });
const dayMonth = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short" });
const full = new Intl.DateTimeFormat("en-GB", {
  day: "numeric",
  month: "short",
  hour: "2-digit",
  minute: "2-digit",
});

export const fmtInt = (n: number) => int.format(Math.round(n));

/** 1,287 → "21h 27m"; 46 → "46m". */
export function fmtDur(min: number) {
  const m = Math.max(0, Math.round(min));
  const h = Math.floor(m / 60);
  const r = m % 60;
  if (h === 0) return `${r}m`;
  return `${h}h ${String(r).padStart(2, "0")}m`;
}

/** A whole plan: 9,360 → "156h". */
export const fmtPlanTotal = (min: number) =>
  min >= 60 && Math.round(min) % 60 === 0 ? `${Math.round(min) / 60}h` : fmtDur(min);

/** Seconds → "00:12:41". */
export function fmtClock(sec: number) {
  const s = Math.max(0, Math.floor(sec));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  return [h, m, r].map((x) => String(x).padStart(2, "0")).join(":");
}

/** Seconds → "00:38" (mm:ss). */
export function fmtMMSS(sec: number) {
  const s = Math.max(0, Math.floor(sec));
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}`;
}

/** kbps → "24.8 Mbps" or "980 kbps". */
export function fmtBitrate(kbps: number | null) {
  if (kbps == null) return "—";
  if (kbps >= 10_000) return `${(kbps / 1000).toFixed(1)} Mbps`;
  return `${fmtInt(kbps)} kbps`;
}

/** The time as the Mac shows it: "7:50 PM", or "19:50" where the 24-hour clock is on. */
const clock = new Intl.DateTimeFormat(undefined, { hour: "numeric", minute: "2-digit" });
export const fmtTime = (d: Date) => clock.format(d).replace(/\s/g, " ");

/** "Mon 3 Nov". A missing/invalid date is unknown, never a fabricated date. */
export const fmtDate = (d: Date | null | undefined) => {
  if (!d || !Number.isFinite(d.getTime())) return "Unknown";
  return `${weekday.format(d)} ${dayMonth.format(d)}`;
};

/**
 * The plan's renewal date after `before`: "Plan resets Mon 3 Nov". Empty when Antcloud
 * gives no date, as for an account without a plan: then there is nothing to say.
 */
export const resetText = (d: Date | null | undefined, before = "Plan resets ", after = "") =>
  d && Number.isFinite(d.getTime()) && d.getFullYear() < 9999 ? `${before}${fmtDate(d)}${after}` : "";

/** Measured bytes, counted like a data plan does (1 GB = 1000 MB). Unmetered sessions read "Not recorded". */
export function fmtBytes(bytes: number | null | undefined): string {
  if (bytes == null || !Number.isFinite(bytes) || bytes <= 0) return "Not recorded";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  let v = bytes;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i += 1;
  }
  return `${v < 10 ? v.toFixed(2) : v < 100 ? v.toFixed(1) : Math.round(v)} ${units[i]}`;
}

/** "3 Nov, 20:05" */
export const fmtFull = (d: Date) => full.format(d);

function sameDay(a: Date, b: Date) {
  return (
    a.getFullYear() === b.getFullYear() &&
    a.getMonth() === b.getMonth() &&
    a.getDate() === b.getDate()
  );
}

/** "Today", "Yesterday" or "Sun 26 Oct". */
export function fmtDay(d: Date, now: Date) {
  if (sameDay(d, now)) return "Today";
  const y = new Date(now);
  y.setDate(now.getDate() - 1);
  if (sameDay(d, y)) return "Yesterday";
  return fmtDate(d);
}

export function daysUntil(target: Date, now: Date) {
  const a = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const b = new Date(target.getFullYear(), target.getMonth(), target.getDate());
  return Math.round((b.getTime() - a.getTime()) / 86_400_000);
}

export function endedLabel(s: Pick<SessionRecord, "ended" | "held">) {
  const map: Record<EndReason, string> = {
    you: "Stopped by you",
    idle: "Idle shutdown",
    kept: `Kept on ${fmtDur(s.held)}`,
    plan: "Out of minutes",
    error: "Ended with an error",
    reset: "Server reset the session",
    lost: "Connection lost",
  };
  return map[s.ended];
}

/** Whether a session ended within the last two minutes. Saved minutes are rounded, so it is not exact. */
export function justEnded(last: Pick<SessionRecord, "start" | "minutes"> | undefined, now: Date): boolean {
  if (!last) return false;
  const sinceEnd = now.getTime() - (last.start.getTime() + last.minutes * 60_000);
  return sinceEnd < 120_000 && sinceEnd > -60_000;
}

export const endShort: Record<EndReason, string> = {
  you: "stopped",
  idle: "idle",
  kept: "kept on",
  plan: "plan empty",
  error: "error",
  reset: "server reset",
  lost: "connection lost",
};

/** Deterministic pseudo-random in [0, 1) from an integer seed. */
export function seeded(seed: number) {
  let s = seed % 2147483647;
  if (s <= 0) s += 2147483646;
  return () => {
    s = (s * 16807) % 2147483647;
    return (s - 1) / 2147483646;
  };
}

/** Settings are stored as "P1080", "Hevc", "LowLatency"; nobody should have to read that. */
export function resolutionLabel(value: string): string {
  if (value === "P2160") return "4K";
  return value.replace(/^P(\d+)$/i, "$1p");
}

const CODEC_LABEL: Record<string, string> = { Hevc: "HEVC", Av1: "AV1", H264: "H.264" };
export const codecLabel = (value: string) => CODEC_LABEL[value] ?? value;

const PRESET_LABEL: Record<string, string> = { LowLatency: "Low latency", FourKHdr: "4K HDR" };
export const presetLabel = (value: string) => PRESET_LABEL[value] ?? value;

export const fmtMbps = (kbps: number) => `${Math.round(kbps / 100) / 10} Mbps`;

/** What the next stream will look like: "1080p, 120 fps, 21.5 Mbps". */
export function streamLine(s: {
  resolution: string;
  fps: number;
  bitrateKbps: number;
  customWidth?: number;
  customHeight?: number;
}): string {
  const size =
    s.resolution === "Custom" && s.customWidth && s.customHeight
      ? `${s.customWidth}×${s.customHeight}`
      : resolutionLabel(s.resolution);
  return `${size}, ${s.fps} fps, ${fmtMbps(s.bitrateKbps)}`;
}

/** Round-trip time; 0 means it was not measured. */
export const rttKnown = (ms: number) => Number.isFinite(ms) && ms > 0;
export function fmtRtt(ms: number): string {
  return rttKnown(ms) ? `${Math.round(ms)} ms` : "Not measured";
}
