import {
  CLIPBOARD_HOTKEY,
  NIGHT_WINDOW,
  RESERVE_RATIO,
  type ClientInfo,
  type DevFlags,
  type HostCaps,
  type MachineInfo,
  type PlanSnapshot,
  type Projection,
  type RecordingStatus,
  type Scenario,
  type ScheduleState,
  type Segment,
  type SessionRecord,
  type SessionSnapshot,
  type SessionState,
  type StreamQualityState,
  type StreamSettings,
  type StreamStatus,
} from "./types";

/* ————————————————————————————————————————————————————————————————————————————
   Shared runtime types + pure assembly logic.

   `NovaState` is the single state bag every screen reads. `assembleState` is
   the ONE place a NovaState is built — the mock controller feeds it from its
   simulation clock, the host controller feeds it from bridge events. The
   gauge math (segments, projection) lives here so host mode renders from the
   exact same logic instead of duplicating it.
   ———————————————————————————————————————————————————————————————————————————— */

export type BridgeMode = "mock" | "host";

/* —————————————————————————————— events ——————————————————————————————— */

export type NovaEvent =
  | { type: "warning"; minutes: number }
  | { type: "planover" }
  | { type: "ready-expired" }
  | { type: "offer-expired" }
  | { type: "pc-stopped" }
  | { type: "cooldown-done" }
  | { type: "stream-started" }
  | { type: "boot-done" }
  | { type: "update-done" };

/* —————————————————————————————— log lines ——————————————————————————————— */

export type LogLevel = "info" | "warn" | "error";

export interface LogLine {
  t: Date;
  level: LogLevel;
  msg: string;
}

/* —————————————————————————————— state bag ——————————————————————————————— */

export interface NovaState {
  /** Which controller is driving: the demo mock or the real host bridge. */
  mode: BridgeMode;
  /** True when the underlying session is the demo mock (demo copy, seeded
   *  history, fake diagnostics are allowed). False in real host mode. */
  demo: boolean;
  /** False until the saved token/session and persisted settings have been
   *  resolved. The shell shows a splash instead of flashing dial/login. */
  hydrated: boolean;
  snapshot: SessionSnapshot;
  plan: PlanSnapshot | null;
  launcherVersion: string;
  vmIp: string | null;
  bootStep: number;
  /** When the present state began (ms since 1970), for "how long already". */
  phaseSince?: number | null;
  queuePosition: number | null;
  queueEtaSec: number | null;
  /** Automatic capacity probes run so far while waiting. */
  queueAttempt?: number | null;
  /** When the next probe is due (ISO string from the host). */
  queueNextAttemptAt?: string | null;
  /** Last probe result, e.g. "all hosts busy". */
  queueLastResult?: string | null;
  readySecLeft: number | null;
  cooldownSecLeft: number | null;
  connectStage: number | null;
  recording: RecordingStatus | null;
  maintenanceMessage: string | null;
  maintenanceStartTime: string | null;
  maintenanceShowOnApp: boolean | null;
  windowsTest: boolean | null;
  serverTime: string | null;
  sessionSec: number;
  idleSec: number;
  heldSec: number;
  stream: StreamStatus | null;
  /** Auto quality: an open offer, or the lowered bitrate for this stream. */
  quality?: StreamQualityState | null;
  latencyHistory: number[];
  bitrateHistory: number[];
  settings: StreamSettings;
  /** Saved scheduled start and the next start; off by default. */
  schedule: ScheduleState;
  recent: SessionRecord[];
  archive: SessionRecord[];
  earlier: { count: number; minutes: number };
  pacePerDay: number;
  resetAt: Date | null;
  now: Date;
  scenario: Scenario;
  flags: DevFlags;
  remaining: number;
  totalMinutes: number;
  reserveMinutes: number;
  segments: Segment[];
  projection: Projection;
  machine: MachineInfo;
  client: ClientInfo;
  caps: HostCaps;
  /** False when the host hasn't reported decoder/monitor capabilities — the
   *  UI must then show "unknown" instead of pretending support. */
  capsKnown: boolean;
  night: { isOpen: boolean; nextOpen: string | null };
  clipboardHotkey: string;
  /** Host-provided session log tail. Empty in mock mode (the mock synthesises
   *  its conversation in logs.ts — clearly labelled demo chatter). */
  logs: LogLine[];
  /** Host-provided diagnostics lines. Empty in mock mode. */
  diagLogs: LogLine[];
}

/* Preset VALUES deliberately live in the host (Core.Models.StreamPresets) and
   are not mirrored here. The UI asks the host through `settings.applyPreset`
   and adopts the settings it returns; a second table in the UI would drift. */

export const HOST_CAPS: HostCaps = {
  h264: true,
  hevc: true,
  av1: true,
  hdr: true,
  yuv444: false,
  maxFps: 240,
  maxWidth: 5120,
};

/** Sentinel for "the host hasn't reported capabilities". Nothing is claimed:
 *  every codec/HDR flag false, limits zero — the UI shows "unknown". */
export const UNKNOWN_CAPS: HostCaps = {
  h264: false,
  hevc: false,
  av1: false,
  hdr: false,
  yuv444: false,
  maxFps: 0,
  maxWidth: 0,
};

export const UNKNOWN_MACHINE: MachineInfo = {
  name: "Unknown",
  region: "Unknown",
  rttMs: 0,
  ip: "—",
  spec: "Unknown",
};

export function defaultSettings(): StreamSettings {
  return {
    preset: "Balanced",
    resolution: "P1080",
    aspectRatio: "R16x9",
    customWidth: 1920,
    customHeight: 1080,
    fps: 60,
    bitrateKbps: 20000,
    codec: "Auto",
    decoder: "Auto",
    hdr: false,
    yuv444: false,
    audio: "Stereo",
    audioOnHost: false,
    displayMode: "Fullscreen",
    vsync: false,
    framePacing: true,
    packetSize: 1392,
    minimumLatencyMs: 5,
    captureSystemKeys: "Fullscreen",
    keepAwake: true,
    quitAfter: false,
    muteOnFocusLoss: true,
    backgroundGamepad: false,
    multiController: true,
    absoluteMouse: true,
    mouseButtonsSwap: false,
    touchscreenTrackpad: true,
    gameOptimizations: true,
    reverseScrollDirection: false,
    swapGamepadButtons: false,
    commandShortcuts: true,
    nightMode: false,
    showPerformanceOverlay: false,
    autoPair: true,
    autoFallback: true,
    recommendProfile: true,
    autoQuality: false,
    openAtLogin: true,
    preflight: true,
    resumePreset: true,
    confirmStop: false,
    reduceMotion: false,
    recordFps: 60,
    recordBitrateKbps: 20000,
    recordHardware: true,
    recordSystemAudio: true,
    recordMic: true,
    screenshotFormat: "PNG",
    instantReplay: false,
    instantReplaySeconds: 60,
    leaveAction: "Ask",
    clipboardSync: false,
    micOn: false,
    filesFromPc: true,
    gpuShare: false,
  };
}

export function defaultSchedule(): ScheduleState {
  return {
    enabled: false,
    mode: "once",
    time: "20:00",
    date: null,
    days: [],
    leadMinutes: 10,
    unusedMinutes: 20,
    nextStartAt: null,
    nextReadyAt: null,
    startedByTimer: false,
  };
}

export function videoDims(s: StreamSettings): { w: number; h: number } {
  if (s.resolution === "Custom") return { w: s.customWidth, h: s.customHeight };
  const h = { P360: 360, P720: 720, P1080: 1080, P1440: 1440, P2160: 2160 }[s.resolution];
  const k = s.aspectRatio === "R16x9" ? 16 / 9 : s.aspectRatio === "R16x10" ? 1.6 : 21 / 9;
  return { w: Math.round((h * k) / 2) * 2, h };
}

/* ————————————————————————— pure gauge math ————————————————————————————— */

/** Is the machine currently on the clock (live segment grows)? */
export function isLivePhase(phase: SessionState): boolean {
  return phase === "Streaming" || phase === "KeepAlive";
}

/** Gauge segments from the plan's records — shared by mock and host. */
export function computeSegments(input: {
  phase: SessionState;
  sessionSec: number;
  heldSec: number;
  recent: SessionRecord[];
  remaining: number;
  total: number;
}): Segment[] {
  const list: Segment[] = [];
  let v = input.remaining;
  if (isLivePhase(input.phase)) {
    const liveMin = input.sessionSec / 60;
    const held = Math.min(liveMin, input.heldSec / 60);
    list.push({ id: "live", from: v, to: v + liveMin, held, kind: "live" });
    v += liveMin;
  }
  for (const s of input.recent) {
    const to = Math.min(input.total, v + s.minutes);
    // More than was used: this session is from before the plan was renewed.
    if (to - v < s.minutes / 2) break;
    list.push({ id: s.id, from: v, to, held: Math.min(s.held, to - v), kind: "session", session: s });
    v = to;
  }
  if (Math.round(input.total - v) > 0)
    list.push({ id: "earlier", from: v, to: input.total, held: 0, kind: "earlier" });
  return list;
}

/** Projection of the tank — shared by mock and host. */
export function computeProjection(input: {
  phase: SessionState;
  keepAlive: boolean;
  remaining: number;
  resetAt: Date | null;
  pacePerDay: number;
}): Projection {
  const burning = isLivePhase(input.phase) && input.keepAlive;
  if (burning) {
    const zeroAt = new Date(Date.now() + input.remaining * 60_000);
    return {
      kind: "burning",
      zeroAt,
      minutesToZero: input.remaining,
      beforeReset: input.resetAt != null && zeroAt < input.resetAt,
    };
  }
  if (input.pacePerDay <= 0 || input.resetAt == null) return { kind: "none" };
  const now = new Date();
  const days = Math.max(0, (input.resetAt.getTime() - now.getTime()) / 86_400_000);
  const left = input.remaining - input.pacePerDay * days;
  if (left >= 0) return { kind: "lasts", leftAtReset: left, pace: input.pacePerDay };
  return {
    kind: "short",
    zeroAt: new Date(now.getTime() + (input.remaining / input.pacePerDay) * 86_400_000),
    pace: input.pacePerDay,
  };
}

export function nightWindow(now: Date, isNightPlan: boolean, serverTime?: string | null, receivedAt = now.getTime()) {
  if (!isNightPlan) return { isOpen: true, nextOpen: null };
  let m: number;
  if (serverTime === undefined) {
    // Only the demo follows the local clock.
    m = now.getHours() * 60 + now.getMinutes();
  } else {
    // Read the hours in the server's offset. With no clock the engine checks at Start.
    const zone = serverTime?.match(/(Z|[+-]\d\d:\d\d)$/)?.[0];
    if (!serverTime || !zone || !Number.isFinite(Date.parse(serverTime))) {
      return { isOpen: true, nextOpen: null };
    }
    const wall = Date.parse(serverTime.slice(0, -zone.length) + "Z");
    const current = new Date(wall + (now.getTime() - receivedAt));
    m = current.getUTCHours() * 60 + current.getUTCMinutes();
  }
  const open = 30; // 00:30
  const close = 9 * 60 + 35; // 09:35
  const isOpen = m >= open && m < close;
  return {
    isOpen,
    nextOpen: isOpen ? null : m < open ? `today at ${NIGHT_WINDOW.open}` : `tomorrow at ${NIGHT_WINDOW.open}`,
  };
}

/* ————————————————————————————— assemble ——————————————————————————————— */

export interface AssembleInput {
  mode: BridgeMode;
  demo: boolean;
  hydrated: boolean;
  phase: SessionState;
  error: ErrorReasonLike;
  keepAlive: boolean;
  vmIp: string | null;
  onSince?: string | null;
  startWaits?: boolean;
  queuePosition: number | null;
  queueEtaSec: number | null;
  /** Automatic capacity probes run so far while waiting. */
  queueAttempt?: number | null;
  /** When the next probe is due (ISO string from the host). */
  queueNextAttemptAt?: string | null;
  /** Last probe result, e.g. "all hosts busy". */
  queueLastResult?: string | null;
  readySecLeft: number | null;
  cooldownSecLeft: number | null;
  connectStage: number | null;
  recording: RecordingStatus | null;
  maintenanceMessage: string | null;
  maintenanceStartTime: string | null;
  maintenanceShowOnApp: boolean | null;
  windowsTest: boolean | null;
  serverTime: string | null;
  serverTimeAt?: number;
  bootStep: number;
  phaseSince?: number | null;
  sessionSec: number;
  idleSec: number;
  heldSec: number;
  stream: StreamStatus | null;
  /** Auto quality: an open offer, or the lowered bitrate for this stream. */
  quality?: StreamQualityState | null;
  latencyHistory: number[];
  bitrateHistory: number[];
  settings: StreamSettings;
  schedule?: ScheduleState;
  recent: SessionRecord[];
  archive: SessionRecord[];
  earlier: { count: number; minutes: number };
  /** Recorded minutes on the plan EXCLUDING the live drift. */
  usedBase: number;
  totalMinutes: number;
  plan: PlanSnapshot | null;
  pacePerDay: number;
  resetAt: Date | null;
  now: Date;
  scenario: Scenario;
  flags: DevFlags;
  machine: MachineInfo;
  client: ClientInfo;
  caps: HostCaps;
  capsKnown: boolean;
  launcherVersion: string;
  /** Host-authoritative minutes left, when the snapshot carries one. */
  timeLeftOverride: number | null;
  /** Host reports an existing VM session that may be resumed. */
  reconnectOffered?: boolean;
  /** Ctrl+F9 hid the stream; the user must choose keep or stop. */
  leavePrompt?: boolean;
  /** Held without an attached stream; the VM may stop within about a minute. */
  holdAtRisk?: boolean;
  holdIsSmall?: boolean;
  holdHasNoStream?: boolean;
  miniStream?: boolean;
  mayStillBeOn?: boolean;
  shutDown?: boolean;
  /** Why the last stream ended by itself, while the PC is still held. */
  streamFailure?: string | null;
  updatedAt: string;
  logs: LogLine[];
  diagLogs: LogLine[];
}

type ErrorReasonLike = import("./types").ErrorReason | "stopNotSent" | null;

export function assembleState(input: AssembleInput): NovaState {
  const liveMin = isLivePhase(input.phase) ? input.sessionSec / 60 : 0;
  const derived = Math.max(0, input.totalMinutes - input.usedBase - liveMin);
  const remaining = input.timeLeftOverride != null ? Math.max(0, input.timeLeftOverride) : derived;
  const active = isLivePhase(input.phase) || input.phase === "Ready";

  return {
    mode: input.mode,
    demo: input.demo,
    hydrated: input.hydrated,
    launcherVersion: input.launcherVersion,
    snapshot: {
      state: input.phase,
      vmIp: input.vmIp,
      onSince: input.onSince,
      startWaits: input.startWaits,
      queuePosition: input.queuePosition,
      timeLeftMinutes: active ? Math.ceil(remaining - 1e-6) : null,
      error: input.error,
      keepAliveEnabled: input.keepAlive,
      reconnectOffered: input.phase === "Ready" ? (input.reconnectOffered ?? false) : undefined,
      leavePrompt: input.phase === "KeepAlive" ? (input.leavePrompt ?? false) : undefined,
      holdAtRisk: input.holdAtRisk ?? false,
      holdIsSmall: input.holdIsSmall ?? false,
      holdHasNoStream: input.holdHasNoStream ?? false,
      miniStream: input.phase === "Streaming" && (input.miniStream ?? false),
      mayStillBeOn: input.phase === "Error" && (input.mayStillBeOn ?? false),
      shutDown: input.phase === "Idle" && (input.shutDown ?? false),
      streamFailure: input.phase === "KeepAlive" ? (input.streamFailure ?? null) : null,
      updatedAt: input.updatedAt,
    },
    plan: input.plan,
    vmIp: input.vmIp,
    bootStep: input.bootStep,
    phaseSince: input.phaseSince ?? null,
    queuePosition: input.queuePosition,
    queueEtaSec: input.queueEtaSec,
    queueAttempt: input.queueAttempt ?? null,
    queueNextAttemptAt: input.queueNextAttemptAt ?? null,
    queueLastResult: input.queueLastResult ?? null,
    readySecLeft: input.readySecLeft,
    cooldownSecLeft: input.cooldownSecLeft,
    connectStage: input.connectStage,
    recording: input.recording,
    maintenanceMessage: input.maintenanceMessage,
    maintenanceStartTime: input.maintenanceStartTime,
    maintenanceShowOnApp: input.maintenanceShowOnApp,
    windowsTest: input.windowsTest,
    serverTime: input.serverTime,
    sessionSec: input.sessionSec,
    idleSec: input.idleSec,
    heldSec: input.heldSec,
    stream: input.stream,
    quality: input.quality ?? null,
    latencyHistory: input.latencyHistory,
    bitrateHistory: input.bitrateHistory,
    settings: input.settings,
    schedule: input.schedule ?? defaultSchedule(),
    recent: input.recent,
    archive: input.archive,
    earlier: input.earlier,
    pacePerDay: input.pacePerDay,
    resetAt: input.resetAt,
    now: input.now,
    scenario: input.scenario,
    flags: input.flags,
    remaining,
    totalMinutes: input.totalMinutes,
    reserveMinutes: Math.round(input.totalMinutes * RESERVE_RATIO),
    segments: computeSegments({
      phase: input.phase,
      sessionSec: input.sessionSec,
      heldSec: input.heldSec,
      recent: input.recent,
      remaining,
      total: input.totalMinutes,
    }),
    projection: computeProjection({
      phase: input.phase,
      keepAlive: input.keepAlive,
      remaining,
      resetAt: input.resetAt,
      pacePerDay: input.pacePerDay,
    }),
    machine: input.machine,
    client: input.client,
    caps: input.caps,
    capsKnown: input.capsKnown,
    night: nightWindow(input.now, input.plan?.isNightPlan ?? false,
      input.demo ? undefined : input.serverTime ?? null, input.serverTimeAt),
    clipboardHotkey: CLIPBOARD_HOTKEY,
    logs: input.logs,
    diagLogs: input.diagLogs,
  };
}
