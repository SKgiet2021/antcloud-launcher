import { STOP_NOT_CONNECTED, STOP_NOT_SENT, failureText } from "@/lib/nova/failureText";
import {
  CLIPBOARD_HOTKEY,
  READY_WINDOW_S,
  type ClientInfo,
  type ClipboardCommand,
  type DevFlags,
  type ErrorReason,
  type HostCaps,
  type MachineInfo,
  type PlanSnapshot,
  type RecordingRequest,
  type RecordingStatus,
  type Scenario,
  type ScheduleConfig,
  type ScheduleState,
  type SessionController,
  type SessionRecord,
  type SessionSnapshot,
  type SessionState,
  type StreamPreset,
  type StreamQualityState,
  type StreamSettings,
  type StreamStatus,
} from "@/lib/nova/types";
import {
  UNKNOWN_CAPS,
  UNKNOWN_MACHINE,
  assembleState,
  defaultSchedule,
  defaultSettings,
  type BridgeMode,
  type LogLine,
  type NovaEvent,
  type NovaState,
} from "@/lib/nova/assemble";
import { mapHostError } from "@/lib/nova/errorMap";
import { errorDef, errorMeansPcIsOff } from "@/lib/nova/errors";
import { justEnded } from "@/lib/nova/format";
import { onShown } from "@/lib/nova/onScreen";
import { toast } from "@/lib/nova/useNova";
import {
  BridgeEvents,
  BridgeMethods,
  type ClipboardPasteResult,
  type DiagnosticsReport,
  type EnvironmentSnapshot,
  type HostSnapshotWire,
  type LogLineWire,
  type NovaBridge,
  type PlanWire,
  type ScreenshotResult,
  type SessionCurrentWire,
  type SessionRecordWire,
  type SessionEventPayload,
  type UpdateCheckResult,
} from "./types";

/* ————————————————————————————————————————————————————————————————————————————
   HostSessionController — the UI-facing controller backed by the Windows host
   through the NovaBridge transport (window.nova: invoke/on).

   Design rules:
   • every authoritative value (snapshot, plan, stream metrics, environment,
     history, logs, settings) comes from the host; nothing is invented.
   • `now` ticks locally (1 s) so timers/clocks move between host pushes; the
     gauge's numbers only move when the host moves them.
   • unknown environment → "Unknown" sentinels; caps stay ALL-OFF (never fake
     HDR/AV1 support) with capsKnown=false so the UI can label them.
   • settings changes are optimistic, then reconciled by `settings.changed`.
   • preset VALUES come from the host (`settings.applyPreset`); the UI keeps no
     second preset table of its own.
   • dev hooks (setState/setFlag/setScenario/injectError) are deliberate
     no-ops here — the host owns the machine; nothing may fake it.
   • contract-method failures map through mapHostError; session-level codes
     flip the controller into the Error phase, login failures rethrow so the
     form can show the host's own message.
   ———————————————————————————————————————————————————————————————————————————— */

export interface NovaController extends SessionController {
  readonly state: NovaState;
  readonly sessionId?: string;
  readonly snapshot: SessionSnapshot;
  readonly plan: PlanSnapshot | null;
  /** "mock" | "host" — drives honest copy and demo-only UI gating. */
  readonly mode: BridgeMode;
  subscribe(listener: () => void): () => void;
  on(cb: (e: NovaEvent) => void): () => void;
  /** Sign-in from the locally stored refresh token (host call). */
  importSaved(): Promise<PlanSnapshot>;
  toggleKeepAlive(): void;
  setKeepAlive(enabled: boolean): void;
  /** True only after the host confirmed the change; false after a rollback. */
  setSettings(patch: Partial<StreamSettings>): Promise<boolean>;
  applyPreset(p: StreamPreset): Promise<boolean>;
  /** Answer the host's leave prompt: keep the PC on or stop it. */
  resolveLeave(keep: boolean): Promise<boolean>;
  /** Ctrl+F9: hide the stream while keeping the PC on. False outside Streaming. */
  hideStream(): Promise<boolean>;
  /** Auto quality offer: true lowers the picture for this stream, false keeps it as it is. */
  lowerQuality?(accept?: boolean): Promise<StreamQualityState | null>;
  /** Re-read the host diagnostics; they are only pushed on request. */
  refreshDiagnostics?(): Promise<void>;
  takeScreenshot(format?: "PNG" | "JPEG"): Promise<string | null>;
  pasteToVm(text?: string): Promise<ClipboardPasteResult>;
  /** Native host actions — open the real store / support surface. */
  openPlans(): void;
  openSupport(): void;
  openSignup(): void;
  checkUpdate(): Promise<import("@/bridge/types").UpdateCheckResult | null>;
  openUpdate(): void;
  downloadUpdate(): Promise<import("@/bridge/types").UpdateDownloadResult>;
  closeApp(): void;
  exportDiagnostics(): Promise<import("@/bridge/types").DiagnosticsExportResult>;
  /** Pre-session link check. Streams progress, resolves with the result. */
  runSpeedTest(
    onProgress?: (p: import("@/bridge/types").SpeedTestProgress) => void,
  ): Promise<import("@/bridge/types").SpeedTestResult | null>;
  /** The last completed run, so the screen survives navigation. */
  lastSpeedTest(): Promise<import("@/bridge/types").SpeedTestResult | null>;
  cancelSpeedTest(): void;
  /* dev hooks — no-ops in host mode */
  injectError(r: import("@/lib/nova/types").ErrorReason | null): void;
  clearError(): void;
  setState(input: SessionState): void;
  setFlag(patch: Partial<DevFlags>): void;
  setScenario(s: Scenario): void;
  runUpdate(): void;
  refreshPlan(): void;
  dispose(): void;
}

const UNKNOWN_CLIENT: ClientInfo = {
  version: "Unknown",
  latestVersion: "Unknown",
  path: "Unknown",
  hash: "—",
  updating: false,
  updateProgress: null,
};

const COOLDOWN_WINDOW_S = 90;

/** Errors whose own texts are about a PC that is off, in words that are true while it runs. */
const WHY_WHILE_ON: Partial<Record<ErrorReason, string>> = {
  serverProblem: "Antcloud's server has a problem. Wait a minute, then try again.",
  planover: "Your plan time has run out.",
  vmissue: "Try again.",
  vmnotfound: "Try again.",
  notRunning: "Try again.",
  unknown: "Try again.",
};

/** Phases in which the PC is certainly on. */
const PC_IS_ON: ReadonlySet<SessionState> = new Set(["Ready", "Connecting", "Streaming", "KeepAlive"]);

/** The graphs of the stream say "last 2 minutes". */
const HISTORY_MS = 120_000;

/** One number of the stream, and when it came. */
interface Reading {
  at: number;
  value: number;
}

/** Changed settings or a preset, waiting for their turn. */
interface SettingsStep {
  change: Partial<StreamSettings> | StreamPreset;
  settle: Array<(ok: boolean) => void>;
}

export class HostSessionController implements NovaController {
  readonly mode: BridgeMode = "host";
  private readonly demo: boolean;

  private listeners = new Set<() => void>();
  private eventCbs = new Set<(e: NovaEvent) => void>();
  private unsubs: Array<() => void> = [];
  private disposed = false;
  private tickTimer: ReturnType<typeof setInterval> | null = null;

  /* host-reported data */
  private snap: HostSnapshotWire = {
    state: "LoggedOut",
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
  };
  private planValue: PlanSnapshot | null = null;
  /** The minutes left as a session said them last. A start clears them at the host, and
   *  the plan is only read at sign-in. Null while the plan is the newer of the two. */
  private timeLeft: number | null = null;
  private env: EnvironmentSnapshot = {};
  private serverTimeAt?: number;
  private records: SessionRecord[] = [];
  private settingsValue: StreamSettings = defaultSettings();
  private settingsConfirmed: StreamSettings = defaultSettings();
  /** False while the startup read could not reach the engine. */
  private settingsRead = false;
  private settingsReading: Promise<void> | null = null;
  private scheduleValue: ScheduleState = defaultSchedule();
  private settingsPending = new Map<
    keyof StreamSettings,
    { id: number; value: StreamSettings[keyof StreamSettings] }
  >();
  private settingsRequestSeq = 0;
  private settingsSending = false;
  private settingsQueue: SettingsStep[] = [];
  private machineValue: MachineInfo = { ...UNKNOWN_MACHINE };
  private capsValue: HostCaps = { ...UNKNOWN_CAPS };
  private capsKnown = false;
  private clientValue: ClientInfo = { ...UNKNOWN_CLIENT };
  private lastSpeedResult: import("@/bridge/types").SpeedTestResult | null = null;
  private speedRunSeq = 0;
  private activeSpeedRun: {
    id: number;
    cancelled: boolean;
    prior: import("@/bridge/types").SpeedTestResult | null;
    cancel: () => void;
  } | null = null;
  private logsBuf: LogLine[] = [];
  private diagBuf: LogLine[] = [];
  private recordingValue: RecordingStatus | null = null;

  /* local presentational state */
  private streamValue: StreamStatus | null = null;
  private qualityValue: StreamQualityState | null = null;
  private latencyHistory: Reading[] = [];
  private lastStreamRttMs = 0;
  /** Host events that already arrived; an older startup reply must not undo them. */
  private readonly pushed = new Set<string>();
  private bitrateHistory: Reading[] = [];
  private sessionSec = 0;
  private idleSec = 0;
  private heldSec = 0;
  /** Finished holds of this session; the running one is counted from idleSince. */
  private heldBeforeSec = 0;
  private liveSince: number | null = null;
  private idleSince: number | null = null;
  private phaseEnteredAt = Date.now();
  private phase: SessionState = "LoggedOut";
  private wasOnBeforeError = false;
  /** The PC was stopped, and Antcloud has had its time to turn it off. */
  private shutDown = false;
  private readySecLeft: number | null = null;
  private cooldownUntil: number | null = null;
  /** A start the host has not answered yet. Asked twice, the host would run the second
   *  one after the first and call a PC that is still starting "ready". */
  private starting: Promise<void> | null = null;
  private startId?: string;
  sessionId?: string;
  /** The cooldown belongs to that start: it goes on by itself once the lost session is closed. */
  private startWaits = false;
  private keepAliveOptimistic: boolean | null = null;
  private keepAliveConfirmed = false;
  private keepAlivePending: { id: number; value: boolean; baseUpdatedAt?: string } | null = null;
  private keepAliveRequestSeq = 0;
  private hydrated = false;
  private bootstrapping = true;
  private snapshotRevision = 0;
  private planRevision = 0;
  private historyRevision = 0;

  state: NovaState;
  /** The state that the pages heard of last. */
  private told: NovaState;

  constructor(private readonly bridge: NovaBridge, opts?: { demo?: boolean }) {
    this.demo = opts?.demo ?? false;
    this.phase = (this.snap.state as SessionState) ?? "LoggedOut";
    this.state = this.told = this.build();
    this.bind();
    void this.bootstrap();
    this.tickTimer = setInterval(() => this.tick(), 1000);
    // Back on screen, the clocks are right at once and not at the next second.
    this.unsubs.push(onShown(() => this.emit()));
  }

  dispose(): void {
    this.disposed = true;
    if (this.tickTimer) clearInterval(this.tickTimer);
    this.tickTimer = null;
    this.unsubs.forEach((u) => {
      try {
        u();
      } catch {
        /* host bridge already gone */
      }
    });
    this.unsubs = [];
  }

  get snapshot(): SessionSnapshot {
    return this.state.snapshot;
  }

  get plan(): PlanSnapshot | null {
    return this.planValue;
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  on(cb: (e: NovaEvent) => void): () => void {
    this.eventCbs.add(cb);
    return () => this.eventCbs.delete(cb);
  }

  /* ————————————————————————————— bootstrap ————————————————————————————— */

  private async bootstrap(): Promise<void> {
    const safe = <T,>(p: Promise<T>): Promise<T | null> => p.catch(() => null);
    const baseSnapshotRevision = this.snapshotRevision;
    const baseHistoryRevision = this.historyRevision;
    const basePlanRevision = this.planRevision;
    // The host asks the vendor's server for this one. On a bad connection that takes a
    // minute, so the splash must not wait for it: it is filled in when it arrives.
    void safe(this.bridge.invoke<EnvironmentSnapshot>(BridgeMethods.environmentGet)).then((env) => {
      if (!env || this.disposed || this.pushed.has(BridgeEvents.environmentChanged)) return;
      this.applyEnvironment(env);
      this.emit();
    });
    const startupSettings = this.bridge.invoke<StreamSettings>(BridgeMethods.settingsGet).then(
      (s) => ({ ok: true as const, s }),
      () => ({ ok: false as const, s: null }),
    );
    const [history, tail, diag, recording, savedSettings, savedSchedule, current] = await Promise.all([
      safe(this.bridge.invoke<SessionRecordWire[]>(BridgeMethods.historyList)),
      safe(this.bridge.invoke<LogLineWire[]>(BridgeMethods.logsTail)),
      safe(this.bridge.invoke<DiagnosticsReport>(BridgeMethods.diagnosticsGet)),
      safe(this.bridge.invoke<RecordingStatus>(BridgeMethods.recordingStatus)),
      startupSettings,
      safe(this.bridge.invoke<Partial<ScheduleState>>(BridgeMethods.scheduleGet)),
      safe(this.bridge.invoke<SessionCurrentWire>(BridgeMethods.sessionCurrent)),
    ]);
    if (this.disposed) return;
    if (history && this.historyRevision === baseHistoryRevision) this.records = history.map(toRecord);
    if (tail) {
      const lines = tail.map(toLogLine);
      const last = lines.at(-1)?.t.getTime() ?? 0;
      this.logsBuf = [...lines, ...this.logsBuf.filter((l) => l.t.getTime() > last)].slice(-500);
    }
    if (diag) this.diagBuf = reportToLines(diag);
    if (recording && !this.pushed.has(BridgeEvents.recordingChanged)) {
      this.recordingValue = toRecording(recording);
    }
    // The host persists settings in NOVA\settings.json. Without this read the
    // UI starts from defaultSettings() every launch and only the fields the
    // user touches during that session are ever written back.
    if (savedSettings.ok) this.settingsRead = true;
    if (savedSettings.s && isStreamSettingsWire(savedSettings.s)) {
      this.applyHostSettings(savedSettings.s, true);
    }
    if (savedSchedule && !this.pushed.has(BridgeEvents.scheduleChanged)) {
      this.scheduleValue = toScheduleState(savedSchedule);
    }
    this.emit();

    if (current) {
      const currentSnapshot = isRestorableSnapshot(current.snapshot) ? current.snapshot : null;
      const currentPlan = isPlanWire(current.plan) ? current.plan : null;
      if (currentSnapshot && (currentPlan || this.planRevision !== basePlanRevision)) {
        this.acceptSnapshot(currentSnapshot, baseSnapshotRevision);
      }
      // This plan was read at sign-in, before the session that is on now.
      if (currentPlan && this.acceptPlan(currentPlan, basePlanRevision)) this.timeLeft = this.snap.timeLeftMinutes ?? null;
    }
    if (isRestorableSnapshot(this.snap) && this.planValue) {
      this.bootstrapping = false;
      this.hydrated = true;
      this.emit();
      return;
    }

    // Resolve the saved login before the shell routes anywhere. Without this
    // the UI flashes the dial, then the login screen, then the dial again
    // while session.importSaved is still in flight.
    try {
      await this.importSaved();
    } catch {
      // No usable saved session; stay on the login screen.
    }
    if (this.disposed) return;
    this.bootstrapping = false;
    this.hydrated = true;
    this.emit();
  }

  private bind(): void {
    const off = (...fns: Array<() => void>) => this.unsubs.push(...fns);
    off(
      this.bridge.on(BridgeEvents.snapshotChanged, (payload) => {
        if (this.acceptSnapshot((payload ?? {}) as HostSnapshotWire)) this.emit();
      }),
      this.bridge.on(BridgeEvents.planChanged, (payload) => {
        if (this.acceptPlan(payload as PlanWire)) this.emit();
      }),
      this.bridge.on(BridgeEvents.streamStatusChanged, (p) => {
        const s = p as StreamStatus | null;
        if (s) {
          const base: StreamStatus = this.streamValue ?? {
            incomingFps: null,
            decodingFps: null,
            latencyMs: null,
            latencyVarianceMs: null,
            bitrateKbps: null,
            audioChannels: null,
            videoWidth: null,
            videoHeight: null,
            videoFps: null,
            firstVideoPacket: false,
            connectionStatus: null,
            pingMs: null,
            networkKbps: null,
          };
          const patch = Object.fromEntries(
            Object.entries(s).filter(
              ([key, value]) => value != null && !(key === "firstVideoPacket" && value === false),
            ),
          );
          this.streamValue = { ...base, ...patch } as StreamStatus;
          const latency = this.streamValue.pingMs ?? this.streamValue.latencyMs;
          const at = Date.now();
          if (latency != null) this.latencyHistory.push({ at, value: latency });
          if (this.streamValue.bitrateKbps != null)
            this.bitrateHistory.push({ at, value: Math.round(this.streamValue.bitrateKbps / 1000) });
        }
        this.emitNumbers();
      }),
      this.bridge.on(BridgeEvents.qualityChanged, (p) => {
        if (this.acceptQuality(p)) this.emit();
      }),
      this.bridge.on(BridgeEvents.timeLeftWarning, (p) => {
        const minutes = (p as { minutes?: number })?.minutes;
        if (typeof minutes === "number") this.emitEvent({ type: "warning", minutes });
      }),
      this.bridge.on(BridgeEvents.sessionEvent, (p) => {
        const e = p as SessionEventPayload;
        if (!e || typeof e.type !== "string") return;
        if (e.type === "warning" && typeof e.minutes === "number") {
          this.emitEvent({ type: "warning", minutes: e.minutes });
          return;
        }
        const known: NovaEvent["type"][] = [
          "planover",
          "ready-expired",
          "offer-expired",
          "pc-stopped",
          "cooldown-done",
          "stream-started",
          "boot-done",
          "update-done",
        ];
        if (known.includes(e.type as NovaEvent["type"])) this.emitEvent({ type: e.type } as NovaEvent);
      }),
      this.bridge.on(BridgeEvents.environmentChanged, (p) => {
        this.pushed.add(BridgeEvents.environmentChanged);
        this.applyEnvironment((p ?? {}) as EnvironmentSnapshot);
        this.emit();
      }),
      this.bridge.on(BridgeEvents.historyChanged, (p) => {
        this.historyRevision++;
        this.records = Array.isArray(p) ? (p as SessionRecordWire[]).map(toRecord) : [];
        this.emit();
      }),
      this.bridge.on(BridgeEvents.logsAppended, (p) => {
        const line = toLogLine(p as LogLineWire);
        this.logsBuf = [...this.logsBuf, line].slice(-500);
        this.emitNumbers();
      }),
      this.bridge.on(BridgeEvents.settingsChanged, (p) => {
        if (p && typeof p === "object" && !Array.isArray(p)) {
          this.applyHostSettings(p as Partial<StreamSettings>);
        }
        this.emit();
      }),
      this.bridge.on(BridgeEvents.scheduleChanged, (p) => {
        this.pushed.add(BridgeEvents.scheduleChanged);
        if (p && typeof p === "object" && !Array.isArray(p)) {
          this.scheduleValue = toScheduleState(p as Partial<ScheduleState>);
        }
        this.emit();
      }),
      this.bridge.on(BridgeEvents.recordingChanged, (p) => {
        this.pushed.add(BridgeEvents.recordingChanged);
        this.recordingValue = toRecording(p as RecordingStatus);
        this.emit();
      }),
      this.bridge.on(BridgeEvents.updateChanged, (p) => {
        const u = (p ?? {}) as { latestVersion?: string | null; progress?: number | null; updating?: boolean };
        this.clientValue = {
          ...this.clientValue,
          latestVersion: u.latestVersion ?? this.clientValue.latestVersion,
          updating: u.updating ?? u.progress != null,
          updateProgress: u.progress ?? null,
        };
        if (u.progress != null && u.progress >= 100) {
          this.clientValue = { ...this.clientValue, updating: false, updateProgress: null };
          this.emitEvent({ type: "update-done" });
        }
        this.emit();
      }),
    );
  }

  async refreshDiagnostics(): Promise<void> {
    try {
      const report = await this.bridge.invoke<DiagnosticsReport>(BridgeMethods.diagnosticsGet);
      if (this.disposed || !report) return;
      this.diagBuf = reportToLines(report);
      this.emit();
    } catch {
      /* keep the last report on screen */
    }
  }

  /** The host does not probe latency itself: use the stream, then the last speed test. */
  private currentRttMs(): number {
    if (this.phase === "Streaming" && this.latencyHistory.length > 0) {
      const recent = this.latencyHistory.slice(-10);
      this.lastStreamRttMs = Math.round(recent.reduce((sum, r) => sum + r.value, 0) / recent.length);
    }
    if (this.lastStreamRttMs > 0) return this.lastStreamRttMs;
    const tested = this.lastSpeedResult?.latencyMs;
    if (typeof tested === "number" && tested > 0) return Math.round(tested);
    return this.machineValue.rttMs;
  }

  private applyEnvironment(env: EnvironmentSnapshot): void {
    this.env = env;
    this.serverTimeAt = Date.now();
    const m = env.machine ?? null;
    this.machineValue = {
      name: m?.name ?? "Unknown",
      region: m?.region ?? "Unknown",
      rttMs: typeof m?.rttMs === "number" ? m.rttMs : 0,
      ip: m?.ip ?? "—",
      spec: m?.spec ?? "Unknown",
    };
    const c = env.caps ?? null;
    this.capsKnown = c != null && Object.values(c).some((v) => v !== undefined && v !== null);
    this.capsValue = { ...UNKNOWN_CAPS, ...(c ?? {}) };
    const cl = env.client ?? null;
    this.clientValue = {
      version: cl?.version ?? "Unknown",
      latestVersion: env.latestVersion ?? cl?.version ?? "Unknown",
      path: cl?.path ?? "Unknown",
      hash: cl?.hash ?? "—",
      updating: env.updating ?? false,
      updateProgress: env.updateProgress ?? null,
    };
  }

  private onPhaseChange(next: SessionState): void {
    if (next === this.phase) return;
    this.wasOnBeforeError = PC_IS_ON.has(this.phase);
    if (next !== "Idle") this.shutDown = next === "Cooldown";
    this.phase = next;
    this.phaseEnteredAt = Date.now();
    if (this.idleSince != null) this.heldBeforeSec += (Date.now() - this.idleSince) / 1000;
    if (isLive(next)) {
      this.liveSince = this.liveSince ?? Date.now();
    } else {
      this.liveSince = null;
      this.sessionSec = 0;
      this.heldSec = 0;
      this.heldBeforeSec = 0;
      this.idleSec = 0;
      this.readySecLeft = null;
      if (next !== "Error") this.streamValue = null;
    }
    if (next !== "Streaming") this.qualityValue = null;
    if (next === "Starting" || next === "Connecting" || next === "Streaming") {
      this.latencyHistory = [];
      this.bitrateHistory = [];
    }
    if (next === "Ready") {
      this.readySecLeft = READY_WINDOW_S;
    }
    if (next === "Cooldown") {
      const updated = parsedTimestamp(this.snap.updatedAt);
      this.cooldownUntil = (updated ?? Date.now()) + COOLDOWN_WINDOW_S * 1000;
    } else {
      this.cooldownUntil = null;
    }
    /* "idle this hold" starts when the client leaves, not when streaming began. */
    this.idleSince = next === "KeepAlive" ? Date.now() : null;
  }

  /* ————————————————————————————— contract ————————————————————————————— */

  async loginWithRefresh(): Promise<PlanSnapshot> {
    const basePlanRevision = this.planRevision;
    const plan = await this.bridge.invoke<PlanWire>(BridgeMethods.sessionLoginWithRefresh);
    if (this.acceptPlan(plan, basePlanRevision)) this.emit();
    await this.refreshHistory();
    return this.planValue ?? toPlan(plan);
  }

  async login(email: string, password: string): Promise<PlanSnapshot> {
    const basePlanRevision = this.planRevision;
    try {
      const plan = await this.bridge.invoke<PlanWire>(BridgeMethods.sessionLogin, { email, password });
      if (this.acceptPlan(plan, basePlanRevision)) this.emit();
      await this.refreshHistory();
      return this.planValue ?? toPlan(plan);
    } catch (e) {
      throw new Error(loginErrorMessage(e));
    }
  }

  async forgotPassword(email: string): Promise<void> {
    await this.bridge.invoke<unknown>(BridgeMethods.sessionForgotPassword, { email });
  }

  async sendOtp(phone: string): Promise<void> {
    await this.bridge.invoke<unknown>(BridgeMethods.sessionSendOtp, { phone });
  }

  async loginWithOtp(phone: string, otp: string): Promise<PlanSnapshot> {
    const basePlanRevision = this.planRevision;
    try {
      const plan = await this.bridge.invoke<PlanWire>(BridgeMethods.sessionLoginWithOtp, { phone, otp });
      if (this.acceptPlan(plan, basePlanRevision)) this.emit();
      await this.refreshHistory();
      return this.planValue ?? toPlan(plan);
    } catch (e) {
      throw new Error(loginErrorMessage(e));
    }
  }

  /** The locally stored refresh token, via the host. */
  async importSaved(): Promise<PlanSnapshot> {
    const basePlanRevision = this.planRevision;
    try {
      const plan = await this.bridge.invoke<PlanWire>(BridgeMethods.sessionImportSaved);
      // Hosts without a stored token (or test bridges) may answer with a
      // generic object; never adopt it as a plan.
      if (!isPlanWire(plan)) {
        throw new Error("No saved session");
      }
      if (this.acceptPlan(plan, basePlanRevision)) this.emit();
      const history = this.refreshHistory();
      if (!this.bootstrapping) await history;
      return this.planValue ?? toPlan(plan);
    } catch (e) {
      throw new Error(loginErrorMessage(e));
    }
  }

  async logout(): Promise<void> {
    await this.bridge.invoke<unknown>(BridgeMethods.sessionLogout);
    this.planRevision++;
    this.historyRevision++;
    this.planValue = null;
    this.records = [];
    this.logsBuf = [];
    this.liveSince = null;
    this.sessionSec = 0;
    this.heldSec = 0;
    this.idleSec = 0;
    this.streamValue = null;
    this.qualityValue = null;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.emit();
  }

  start(options: { settings: StreamSettings; keepAlive: boolean }): Promise<void> {
    if (this.starting) return this.starting;
    const run = this.startOnce(options).finally(() => {
      // stop() lets go of this start; a newer start owns these fields then.
      if (this.starting !== run) return;
      this.starting = null;
      this.startId = undefined;
      this.startWaits = false;
      if (this.snap.state === "Cooldown" && !this.snap.startWaits) this.sessionId = undefined;
      this.emit();
    });
    this.starting = run;
    return run;
  }

  private async startOnce(options: { settings: StreamSettings; keepAlive: boolean }): Promise<void> {
    const startId = `${Date.now()}-${Math.random()}`;
    this.startId = startId;
    const pending = this.settingsToSend(options.settings);
    const settings = pending instanceof Promise ? await pending : pending;
    if (this.startId !== startId) return;
    this.settingsValue = settings;
    this.keepAliveOptimistic = options.keepAlive;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.emit();
    try {
      if (this.startId !== startId) return;
      await this.bridge.invoke<unknown>(BridgeMethods.sessionStart, {
        startId,
        settings,
        keepAlive: options.keepAlive,
      });
    } catch (e) {
      this.keepAliveOptimistic = null;
      if (this.startId === startId) await this.failFrom(e);
    }
  }

  async connect(settings: StreamSettings): Promise<void> {
    const pending = this.settingsToSend(settings);
    const send = pending instanceof Promise ? await pending : pending;
    this.settingsValue = send;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.emit();
    try {
      await this.bridge.invoke<unknown>(BridgeMethods.sessionConnect, { settings: send });
    } catch (e) {
      await this.failFrom(e, "The stream didn't open", "Your PC is still on.");
    }
  }

  async enableKeepAlive(settings: StreamSettings): Promise<void> {
    const pending = this.settingsToSend(settings);
    const send = pending instanceof Promise ? await pending : pending;
    this.settingsValue = send;
    this.keepAliveOptimistic = true;
    this.emit();
    try {
      await this.bridge.invoke<unknown>(BridgeMethods.sessionEnableKeepAlive, { settings: send });
    } catch (e) {
      this.keepAliveOptimistic = null;
      await this.failFrom(
        e,
        "Your PC isn't kept on yet",
        "It is still on, but turns itself off after a short while.",
      );
    }
  }

  async disconnect(): Promise<void> {
    await this.bridge.invoke<unknown>(BridgeMethods.sessionDisconnect);
  }

  async stop(): Promise<void> {
    const startId = this.startId;
    if (this.starting) {
      // Let go of the start that runs so the next start sends its own.
      this.starting = null;
      this.startWaits = false;
      if (this.snap.state === "Cooldown" && !this.snap.startWaits) this.sessionId = undefined;
      this.emit();
    }
    this.startId = undefined;
    const result = await this.bridge.invoke<{ sent: boolean; cancelled: boolean } | null>(
      BridgeMethods.sessionStop,
      startId ? { startId } : undefined,
    );
    if (result?.sent === false && !result.cancelled) {
      // A reconnect offer was never a live connection to this Mac.
      throw new Error(this.snap.reconnectOffered === true ? STOP_NOT_CONNECTED : STOP_NOT_SENT);
    }
  }

  async resolveLeave(keep: boolean): Promise<boolean> {
    try {
      const result = await this.bridge.invoke<unknown>(BridgeMethods.sessionResolveLeave, { keep });
      return !hostRejected(result);
    } catch {
      return false;
    }
  }

  async hideStream(): Promise<boolean> {
    if (this.phase !== "Streaming") return false;
    try {
      const result = await this.bridge.invoke<unknown>(BridgeMethods.sessionHideStream);
      return !hostRejected(result);
    } catch {
      return false;
    }
  }

  async lowerQuality(accept = true): Promise<StreamQualityState | null> {
    if (this.phase !== "Streaming") return null;
    const result = await this.bridge.invoke<unknown>(BridgeMethods.sessionLowerQuality, { accept });
    if (this.acceptQuality(result)) this.emit();
    return this.qualityValue;
  }

  private acceptQuality(payload: unknown): boolean {
    if (!payload || typeof payload !== "object") return false;
    const q = payload as Partial<StreamQualityState>;
    if (
      typeof q.offer !== "boolean" ||
      typeof q.lowered !== "boolean" ||
      typeof q.ceilingKbps !== "number" ||
      typeof q.recording !== "boolean"
    ) {
      return false;
    }
    this.qualityValue = {
      offer: q.offer,
      lowered: q.lowered,
      bitrateKbps: typeof q.bitrateKbps === "number" ? q.bitrateKbps : null,
      ceilingKbps: q.ceilingKbps,
      recording: q.recording,
    };
    return true;
  }

  async startRecording(request?: RecordingRequest): Promise<void> {
    const status = await this.bridge.invoke<RecordingStatus>(BridgeMethods.recordingStart, request ?? {});
    this.recordingValue = toRecording(status);
    this.emit();
  }

  async pauseRecording(): Promise<void> {
    const status = await this.bridge.invoke<RecordingStatus>(BridgeMethods.recordingPause);
    this.recordingValue = toRecording(status);
    this.emit();
  }

  async resumeRecording(): Promise<void> {
    const status = await this.bridge.invoke<RecordingStatus>(BridgeMethods.recordingResume);
    this.recordingValue = toRecording(status);
    this.emit();
  }

  async stopRecording(): Promise<void> {
    const status = await this.bridge.invoke<RecordingStatus>(BridgeMethods.recordingStop);
    this.recordingValue = toRecording(status);
    this.emit();
  }

  async takeScreenshot(format?: "PNG" | "JPEG"): Promise<string | null> {
    const result = await this.bridge.invoke<ScreenshotResult>(BridgeMethods.recordingScreenshot, { format });
    if (!result?.ok) throw new Error(result?.error ?? "Screenshot failed.");
    return result.path ?? null;
  }

  async setMiniStream(on: boolean): Promise<void> {
    await this.bridge.invoke<null>(BridgeMethods.sessionMiniStream, { on });
  }

  async saveReplay(): Promise<void> {
    await this.bridge.invoke<null>(BridgeMethods.sessionSaveReplay);
  }

  createClipboardPasteCommand(text?: string): ClipboardCommand {
    return { hotkey: CLIPBOARD_HOTKEY, text };
  }

  /** Host action: stage text on the PC side so Ctrl+Alt+Shift+V pastes it in the VM. */
  async pasteToVm(text?: string): Promise<ClipboardPasteResult> {
    try {
      const r = await this.bridge.invoke<ClipboardPasteResult | boolean>(BridgeMethods.clipboardPaste, { text });
      if (typeof r === "boolean") return { ok: r };
      return r ?? { ok: true };
    } catch (e) {
      return { ok: false, message: failureText(e) };
    }
  }

  openPlans(): void {
    void this.bridge.invoke<unknown>(BridgeMethods.shellOpenPlans).catch(() => {});
  }

  openSignup(): void {
    void this.bridge.invoke<unknown>(BridgeMethods.shellOpenSignup).catch(() => {});
  }

  openSupport(): void {
    void this.bridge.invoke<unknown>(BridgeMethods.shellOpenSupport).catch(() => {});
  }

  async runSpeedTest(
    onProgress?: (p: import("@/bridge/types").SpeedTestProgress) => void,
  ): Promise<import("@/bridge/types").SpeedTestResult | null> {
    let cancelRun!: () => void;
    const cancelSignal = new Promise<void>((resolve) => {
      cancelRun = resolve;
    });
    const run = {
      id: ++this.speedRunSeq,
      cancelled: false,
      prior: this.lastSpeedResult,
      cancel: cancelRun,
    };
    if (this.activeSpeedRun) {
      this.activeSpeedRun.cancelled = true;
      this.activeSpeedRun.cancel();
    }
    this.activeSpeedRun = run;
    const off = onProgress
      ? this.bridge.on(BridgeEvents.speedTestProgress, (p) => {
          if (!run.cancelled && this.activeSpeedRun === run) {
            onProgress(p as import("@/bridge/types").SpeedTestProgress);
          }
        })
      : null;
    try {
      const invocation = this.bridge.invoke<unknown>(BridgeMethods.speedTestRun).then(
        (result) => ({ kind: "result" as const, result }),
        (error) => ({ kind: "error" as const, error }),
      );
      const outcome = await Promise.race([
        invocation,
        cancelSignal.then(() => ({ kind: "cancelled" as const })),
      ]);
      if (outcome.kind === "cancelled" || run.cancelled || this.activeSpeedRun !== run) {
        return await this.priorSpeedTestResult(run);
      }
      if (outcome.kind === "error") {
        if (isCancellationText(errorMessage(outcome.error))) {
          return await this.priorSpeedTestResult(run);
        }
        return { verdict: "unreachable", error: failureText(outcome.error, SPEED_TEST_FAILED) };
      }
      const result = outcome.result;
      if (isCancelledSpeedTestResult(result)) return await this.priorSpeedTestResult(run);
      if (!isSpeedTestResult(result)) {
        return { verdict: "unreachable", error: "Speed test returned no valid result." };
      }
      this.lastSpeedResult = result;
      this.emit();
      return result;
    } catch (e) {
      if (run.cancelled || this.activeSpeedRun !== run || isCancellationText(errorMessage(e))) {
        return await this.priorSpeedTestResult(run);
      }
      return {
        verdict: "unreachable",
        error: failureText(e, SPEED_TEST_FAILED),
      };
    } finally {
      off?.();
      if (this.activeSpeedRun === run) this.activeSpeedRun = null;
    }
  }

  private async priorSpeedTestResult(run: {
    id: number;
    cancelled: boolean;
    prior: import("@/bridge/types").SpeedTestResult | null;
  }): Promise<import("@/bridge/types").SpeedTestResult | null> {
    if (run.prior) return run.prior;
    if (this.activeSpeedRun === run && this.lastSpeedResult) return this.lastSpeedResult;
    try {
      const status = await this.bridge.invoke<unknown>(BridgeMethods.speedTestStatus);
      if (!isSpeedTestResult(status) || isCancelledSpeedTestResult(status)) return null;
      if (this.activeSpeedRun === run && this.lastSpeedResult == null) {
        this.lastSpeedResult = status;
        this.emit();
      }
      return status;
    } catch {
      return null;
    }
  }

  async lastSpeedTest(): Promise<import("@/bridge/types").SpeedTestResult | null> {
    try {
      const status = await this.bridge.invoke<unknown>(BridgeMethods.speedTestStatus);
      if (isSpeedTestResult(status) && !isCancelledSpeedTestResult(status)) {
        this.lastSpeedResult = status;
        this.emit();
        return status;
      }
    } catch {
      /* fall back to the last valid result observed by this controller */
    }
    return this.lastSpeedResult;
  }

  cancelSpeedTest(): void {
    const run = this.activeSpeedRun;
    if (run) {
      run.cancelled = true;
      run.cancel();
    }
    void this.bridge.invoke<unknown>(BridgeMethods.speedTestCancel).catch(() => {});
  }

  async checkUpdate(): Promise<import("@/bridge/types").UpdateCheckResult | null> {
    try {
      const result = await this.bridge.invoke<unknown>(BridgeMethods.updateCheck);
      return isUpdateCheckResult(result) ? result : null;
    } catch (e) {
      return { available: false, error: failureText(e) };
    }
  }

  openUpdate(): void {
    void this.bridge.invoke<unknown>(BridgeMethods.shellOpenUpdate).catch(() => {});
  }

  async downloadUpdate(): Promise<import("@/bridge/types").UpdateDownloadResult> {
    try {
      return await this.bridge.invoke<import("@/bridge/types").UpdateDownloadResult>(
        BridgeMethods.updateDownload,
      );
    } catch (e) {
      return { ok: false, error: failureText(e) };
    }
  }

  closeApp(): void {
    void this.bridge.invoke<unknown>(BridgeMethods.windowClose).catch(() => {});
  }

  async exportDiagnostics(): Promise<import("@/bridge/types").DiagnosticsExportResult> {
    try {
      return await this.bridge.invoke<import("@/bridge/types").DiagnosticsExportResult>(
        BridgeMethods.diagnosticsExport,
      );
    } catch (e) {
      return { ok: false, error: failureText(e) };
    }
  }

  /* ——————————————————————— settings / keepalive ——————————————————————— */

  setSettings(patch: Partial<StreamSettings>): Promise<boolean> {
    const requestId = ++this.settingsRequestSeq;
    const entries: Array<[keyof StreamSettings, StreamSettings[keyof StreamSettings]]> = [];
    const next = { ...this.settingsValue };
    for (const rawKey of Object.keys(patch)) {
      const key = rawKey as keyof StreamSettings;
      const value = patch[key];
      if (value === undefined) continue;
      entries.push([key, value as StreamSettings[keyof StreamSettings]]);
      (next as unknown as Record<string, unknown>)[key] = value;
      this.settingsPending.set(key, { id: requestId, value: value as StreamSettings[keyof StreamSettings] });
    }
    this.settingsValue = next;
    this.emit();
    return new Promise((resolve) => {
      const settle = (ok: boolean) =>
        resolve(
          ok
            ? this.settingsRequestSucceeded(requestId, entries)
            : this.settingsRequestFailed(requestId, entries),
        );
      const last = this.settingsQueue.at(-1);
      if (last && typeof last.change === "object") {
        Object.assign(last.change, patch);
        last.settle.push(settle);
        return;
      }
      this.settingsQueue.push({ change: { ...patch }, settle: [settle] });
      void this.sendSettings();
    });
  }

  /** One at a time and in order. The host handles calls side by side, so while a
   *  slider moves, an older value could otherwise be the last one it saves. */
  private async sendSettings(): Promise<void> {
    if (this.settingsSending) return;
    this.settingsSending = true;
    let step: SettingsStep | undefined;
    while ((step = this.settingsQueue.shift())) {
      const { change, settle } = step;
      let ok = false;
      try {
        if (typeof change !== "string") {
          const read = this.readHostSettings();
          if (read) await read;
        }
        ok =
          typeof change === "string"
            ? await this.sendPreset(change)
            : !hostRejected(await this.bridge.invoke<unknown>(BridgeMethods.settingsSet, change));
      } catch {
        /* told to the callers below */
      }
      for (const done of settle) done(ok);
    }
    this.settingsSending = false;
  }

  applyPreset(p: StreamPreset): Promise<boolean> {
    return new Promise((settle) => {
      this.settingsQueue.push({ change: p, settle: [settle] });
      void this.sendSettings();
    });
  }

  private async sendPreset(preset: StreamPreset): Promise<boolean> {
    /* Preset VALUES are owned by the host (Core.Models.StreamPresets). Ask it
       to apply the preset and adopt exactly what it returns; `settings.changed`
       (emitted by the host right after) reconciles the same values. The UI
       deliberately keeps no preset table of its own to drift from the host. */
    const hostSettings = await this.bridge.invoke<unknown>(BridgeMethods.settingsApplyPreset, { preset });
    if (!isStreamSettingsWire(hostSettings)) return false;
    this.applyHostSettings(hostSettings);
    this.emit();
    return true;
  }

  toggleKeepAlive(): void {
    const cur = this.keepAliveOptimistic ?? this.keepAliveConfirmed;
    this.requestKeepAlive(BridgeMethods.keepAliveToggle, undefined, !cur);
  }

  setKeepAlive(enabled: boolean): void {
    this.requestKeepAlive(BridgeMethods.keepAliveSet, { enabled }, enabled);
  }

  private requestKeepAlive(
    method: string,
    payload: { enabled: boolean } | undefined,
    enabled: boolean,
  ): void {
    const id = ++this.keepAliveRequestSeq;
    this.keepAlivePending = {
      id,
      value: enabled,
      baseUpdatedAt: this.snap.updatedAt,
    };
    this.keepAliveOptimistic = enabled;
    this.emit();
    void this.bridge
      .invoke<unknown>(method, payload)
      .then(() => this.keepAliveRequestSucceeded(id, enabled))
      .catch(() => this.keepAliveRequestFailed(id));
  }

  /* ———————————————————————— dev hooks (no-ops) ———————————————————————— */

  injectError(_r: import("@/lib/nova/types").ErrorReason | null): void {
    /* host mode: the host owns error states — nothing may fake one. */
  }

  clearError(): void {
    void this.bridge.invoke<unknown>(BridgeMethods.sessionDismissError).catch(() => {});
  }

  setState(_input: SessionState): void {
    /* host mode: no state faking. */
  }

  setFlag(_patch: Partial<DevFlags>): void {
    /* host mode: dev flags are demo-only. */
  }

  setScenario(_s: Scenario): void {
    /* host mode: no scenario seeding. */
  }

  runUpdate(): void {
    void this.checkUpdate().then((result) => {
      if (this.disposed || !result) return;
      const updateError = typeof result.error === "string" && result.error.trim() ? result.error.trim() : null;
      if (updateError) return;
      const p = result.progress;
      const progress =
        result.available && typeof p === "number" && Number.isFinite(p) && p > 0 && p < 100
          ? p
          : null;
      let latestVersion = this.clientValue.latestVersion;
      if (typeof result.latestVersion === "string" && result.latestVersion.trim()) {
        latestVersion = result.latestVersion;
      } else if (!result.available && this.clientValue.version !== "Unknown") {
        latestVersion = this.clientValue.version;
      }
      this.clientValue = {
        ...this.clientValue,
        latestVersion,
        updating: progress != null,
        updateProgress: progress,
      };
      this.emit();
    });
  }

  refreshPlan(): void {
    /* host mode: the plan arrives from the host via planChanged. */
  }

  /* ——————————————————————————— scheduled start ——————————————————————————— */

  async setSchedule(config: ScheduleConfig): Promise<ScheduleState> {
    const result = await this.bridge.invoke<Partial<ScheduleState>>(BridgeMethods.scheduleSet, config);
    const state = toScheduleState(result);
    this.scheduleValue = state;
    this.emit();
    return state;
  }

  async skipNextStart(readyAt: string, undo = false): Promise<ScheduleState> {
    const payload = undo ? { readyAt, undo: true } : { readyAt };
    const result = await this.bridge.invoke<Partial<ScheduleState>>(BridgeMethods.scheduleSkip, payload);
    const state = toScheduleState(result);
    this.scheduleValue = state;
    this.emit();
    return state;
  }

  /* ————————————————————————————— internals ————————————————————————————— */

  /** Read the saved settings again when the startup read could not reach the engine. */
  private readHostSettings(): Promise<void> | null {
    if (this.settingsRead || this.bootstrapping) return null;
    if (!this.settingsReading) {
      this.settingsReading = this.bridge
        .invoke<StreamSettings>(BridgeMethods.settingsGet)
        .then(
          (saved) => {
            if (isStreamSettingsWire(saved)) {
              this.applyHostSettings(saved, true);
              this.settingsRead = true;
              this.emit();
            }
          },
          () => {},
        )
        .finally(() => {
          this.settingsReading = null;
        });
    }
    return this.settingsReading;
  }

  /** The retry merges saved values with the owner's pending changes. */
  private settingsToSend(settings: StreamSettings): StreamSettings | Promise<StreamSettings> {
    const read = this.readHostSettings();
    if (!read) return settings;
    return read.then(() => this.settingsRead ? { ...this.settingsValue } : settings);
  }

  private applyHostSettings(patch: Partial<StreamSettings>, preservePending = false): void {
    const confirmed = { ...this.settingsConfirmed };
    const display = { ...this.settingsValue };
    for (const rawKey of Object.keys(patch)) {
      const key = rawKey as keyof StreamSettings;
      const value = patch[key];
      if (value === undefined) continue;
      (confirmed as unknown as Record<string, unknown>)[key] = value;
      if (preservePending && this.settingsPending.has(key)) continue;
      // Changed again since: the newer value is about to be sent.
      if (this.settingsQueue.some(({ change }) => typeof change === "object" && key in change)) continue;
      (display as unknown as Record<string, unknown>)[key] = value;
      this.settingsPending.delete(key);
    }
    this.settingsConfirmed = confirmed;
    this.settingsValue = display;
  }

  private settingsRequestSucceeded(
    requestId: number,
    entries: Array<[keyof StreamSettings, StreamSettings[keyof StreamSettings]]>,
  ): boolean {
    if (this.disposed) return false;
    const confirmed = { ...this.settingsConfirmed };
    for (const [key, value] of entries) {
      const pending = this.settingsPending.get(key);
      if (!pending || pending.id < requestId) continue;
      (confirmed as unknown as Record<string, unknown>)[key] = value;
      if (pending.id === requestId) this.settingsPending.delete(key);
    }
    this.settingsConfirmed = confirmed;
    return true;
  }

  private settingsRequestFailed(
    requestId: number,
    entries: Array<[keyof StreamSettings, StreamSettings[keyof StreamSettings]]>,
  ): boolean {
    if (this.disposed) return false;
    const next = { ...this.settingsValue };
    let rolledBack = false;
    let stillCurrent = false;
    for (const [key] of entries) {
      const pending = this.settingsPending.get(key);
      if (!pending || pending.id !== requestId) continue;
      stillCurrent = true;
      this.settingsPending.delete(key);
      const confirmed = (this.settingsConfirmed as unknown as Record<string, unknown>)[key];
      if ((next as unknown as Record<string, unknown>)[key] !== confirmed) {
        (next as unknown as Record<string, unknown>)[key] = confirmed;
        rolledBack = true;
      }
    }
    if (rolledBack) {
      this.settingsValue = next;
      this.emit();
    }
    if (stillCurrent) {
      toast.error("Setting not saved", "The previous setting is still in use. Try again.");
    }
    return false;
  }

  private keepAliveRequestSucceeded(requestId: number, value: boolean): void {
    if (this.disposed) return;
    const pending = this.keepAlivePending;
    if (!pending || pending.id < requestId) return;
    this.keepAliveConfirmed = value;
    if (pending.id === requestId) {
      this.keepAlivePending = null;
      this.keepAliveOptimistic = null;
    }
  }

  private keepAliveRequestFailed(requestId: number): void {
    if (this.disposed) return;
    if (this.keepAlivePending?.id === requestId) {
      this.keepAlivePending = null;
      this.keepAliveOptimistic = null;
      this.emit();
    }
    toast.error("Keeping your PC on was not changed", "Try again.");
  }

  private acceptSnapshot(next: HostSnapshotWire, baseRevision?: number): boolean {
    if (isOlderTimestamp(next.updatedAt, this.snap.updatedAt)) return false;
    if (
      baseRevision != null &&
      baseRevision !== this.snapshotRevision &&
      !isNewerTimestamp(next.updatedAt, this.snap.updatedAt)
    ) {
      return false;
    }
    const left = next.timeLeftMinutes ?? null;
    if (left != null && left !== this.snap.timeLeftMinutes) this.timeLeft = left;
    // A start or a reconnect offer may not have an onSince yet.
    this.startWaits = next.state === "Cooldown" && this.startId != null;
    if (this.startWaits || (next.state === "Cooldown" && next.startWaits)) {
      this.sessionId = this.startId ?? (this.snap.startWaits ? this.sessionId : undefined)
        ?? next.updatedAt ?? String(Date.now());
    } else if (next.state === "Idle" || next.state === "LoggedOut" || next.state === "Cooldown") {
      this.sessionId = undefined;
    } else if (!this.sessionId || (next.onSince && this.snap.onSince && next.onSince !== this.snap.onSince)) {
      this.sessionId = next.onSince ?? next.updatedAt ?? String(Date.now());
    }
    this.snap = next;
    this.snapshotRevision++;
    const hostKeepAlive = next.keepAliveEnabled === true;
    this.keepAliveConfirmed = hostKeepAlive;
    if (this.keepAlivePending) {
      const pending = this.keepAlivePending;
      if (hostKeepAlive === pending.value || isHostUpdateNewer(next.updatedAt, pending.baseUpdatedAt)) {
        this.keepAlivePending = null;
        this.keepAliveOptimistic = null;
      }
    } else {
      this.keepAliveOptimistic = null;
    }
    this.onPhaseChange(String(next.state ?? "LoggedOut") as SessionState);
    return true;
  }

  private acceptPlan(next: PlanWire | null | undefined, baseRevision?: number): boolean {
    if (baseRevision != null && baseRevision !== this.planRevision) return false;
    this.planValue = toPlan(next);
    this.timeLeft = null;
    this.planRevision++;
    return true;
  }

  /** `title` and `on` say what did not work and how the PC is, for a call made while it runs. */
  private async failFrom(e: unknown, title?: string, on?: string): Promise<void> {
    const reason = mapHostError(errorMessage(e));
    let current: SessionCurrentWire | null = null;
    try {
      const reply = await this.bridge.invoke<SessionCurrentWire>(BridgeMethods.sessionCurrent);
      if (reply && typeof reply === "object" && !Array.isArray(reply)) current = reply;
    } catch {
      /* the call failed and the host cannot say what is still running */
    }
    if (this.disposed) return;
    const snapshot = current?.snapshot;
    if (snapshot && typeof snapshot.state === "string" && snapshot.state.length > 0) {
      if (this.acceptSnapshot(snapshot)) this.emit();
      if (snapshot.state !== "Error") {
        const def = errorDef(reason);
        const why = WHY_WHILE_ON[reason];
        if (title && why && /^(Ready|KeepAlive|Connecting|Streaming)$/.test(snapshot.state)) {
          toast.error(title, `${on} ${why}`);
        } else {
          toast.error(def.title, def.body);
        }
      }
      return;
    }
    if (reason !== "unknown") {
      if (this.phase !== "Error") this.wasOnBeforeError = PC_IS_ON.has(this.phase);
      this.snap = { ...this.snap, state: "Error", error: reason };
      this.phase = "Error";
      this.phaseEnteredAt = Date.now();
      this.emit();
    }
  }

  private async refreshHistory(): Promise<void> {
    if (!this.planValue) return;
    const revision = ++this.historyRevision;
    try {
      const history = await this.bridge.invoke<SessionRecordWire[]>(BridgeMethods.historyList);
      if (this.disposed || revision !== this.historyRevision || !Array.isArray(history)) return;
      this.records = history.map(toRecord);
      this.emit();
    } catch {
      /* keep the records the page already has */
    }
  }

  private emitEvent(e: NovaEvent): void {
    this.eventCbs.forEach((cb) => cb(e));
  }

  private emit(): void {
    this.state = this.build();
    this.tell();
  }

  /** Only numbers moved: a window that nobody can see hears of them when it is back. */
  private emitNumbers(): void {
    if (typeof document === "undefined") return;
    if (!document.hidden) return this.emit();
    this.state = this.build();
  }

  private tell(): void {
    this.told = this.state;
    this.listeners.forEach((l) => l());
  }

  private pacePerDay(): number {
    const weekAgo = Date.now() - 7 * 86_400_000;
    const week = this.records.filter((r) => r.start.getTime() >= weekAgo);
    if (week.length === 0) return 0;
    const total = week.reduce((t, r) => t + r.minutes, 0);
    const oldest = week.length < this.records.length
      ? weekAgo
      : week.reduce((o, r) => Math.min(o, r.start.getTime()), Date.now());
    const days = Math.max(1, (Date.now() - oldest) / 86_400_000);
    return Math.round(total / days);
  }

  /** The state as the person sees it. The host also says "Cooldown" in two cases that are none. */
  private shownPhase(): SessionState {
    const phase = String(this.snap.state ?? "LoggedOut") as SessionState;
    if (phase !== "Cooldown") return phase;
    if (this.startWaits || this.snap.startWaits) return "Starting";
    // The host's timer stands still while the Mac sleeps, but by the clock it allows a start.
    const over = this.cooldownUntil != null && Date.now() > this.cooldownUntil + 2000;
    return over ? "Idle" : phase;
  }

  private build(): NovaState {
    const phase = this.shownPhase();
    const live = isLive(phase);
    const sessionSec = live && this.liveSince ? (Date.now() - this.liveSince) / 1000 : 0;
    if (live) this.sessionSec = sessionSec;
    if (phase === "KeepAlive") {
      this.idleSec = this.idleSince != null ? (Date.now() - this.idleSince) / 1000 : 0;
    } else {
      this.idleSec = 0;
    }
    this.heldSec = live ? this.heldBeforeSec + this.idleSec : 0;

    /* Boot progress comes from the host's phase only — no timer may mark a
       step done. Starting has reserved nothing yet; Booting means the host is
       reserved and the disk attached (Windows starting); Connecting means
       Windows is up and the stream is opening; Ready means the boot finished. */
    let bootStep = 0;
    if (phase === "Booting") bootStep = 2;
    else if (phase === "Connecting") bootStep = 3;
    else if (phase === "Ready") bootStep = 4;

    let readySecLeft = this.readySecLeft;
    if (phase === "Ready") {
      readySecLeft = Math.max(0, READY_WINDOW_S - (Date.now() - this.phaseEnteredAt) / 1000);
      this.readySecLeft = readySecLeft;
    }

    const oldest = Date.now() - HISTORY_MS;
    this.latencyHistory = this.latencyHistory.filter((r) => r.at > oldest);
    this.bitrateHistory = this.bitrateHistory.filter((r) => r.at > oldest);

    const left = this.timeLeft;
    const plan = this.planValue && left != null
      ? { ...this.planValue, usedMinutes: Math.max(0, this.planValue.totalMinutes - left), leftMinutes: left }
      : this.planValue;
    const liveMin = live ? sessionSec / 60 : 0;
    const recordsSum = this.records.reduce((t, r) => t + r.minutes, 0);
    const usedBase = plan ? Math.max(0, plan.usedMinutes - liveMin) : 0;
    const earlierMinutes = plan ? Math.max(0, Math.round(plan.usedMinutes - recordsSum - liveMin)) : 0;
    const recent = this.records.slice(0, 5);
    const archive = this.records.slice(5);
    const keepAlive = this.keepAliveOptimistic ?? this.keepAliveConfirmed;
    const resetAt = parseRenewDate(plan?.renewDate);

    return assembleState({
      mode: this.mode,
      launcherVersion: this.env.launcherVersion ?? "Unknown",
      demo: this.demo,
      hydrated: this.hydrated,
      phase,
      reconnectOffered: this.snap.reconnectOffered === true && phase === "Ready",
      leavePrompt: this.snap.leavePrompt === true,
      holdAtRisk: this.snap.holdAtRisk === true,
      streamFailure: this.snap.streamFailure ?? null,
      holdIsSmall: this.snap.holdIsSmall === true,
      holdHasNoStream: this.snap.holdHasNoStream === true,
      miniStream: this.snap.miniStream === true,
      error: this.snap.error === "stopNotSent" ? "stopNotSent" : this.snap.error ? mapHostError(this.snap.error) : null,
      mayStillBeOn: this.wasOnBeforeError && !errorMeansPcIsOff(mapHostError(this.snap.error)),
      shutDown: this.shutDown,
      keepAlive,
      vmIp: this.snap.vmIp ?? null,
      onSince: this.snap.onSince,
      startWaits: phase === "Starting" && this.snap.state === "Cooldown",
      queuePosition: this.snap.queuePosition ?? null,
      queueAttempt: this.snap.queueAttempt ?? null,
      queueNextAttemptAt: this.snap.queueNextAttemptAt ?? null,
      queueLastResult: this.snap.queueLastResult ?? null,
      queueEtaSec: null,
      readySecLeft: phase === "Ready" ? readySecLeft : null,
      cooldownSecLeft:
        phase !== "Idle" && this.cooldownUntil != null
          ? Math.max(0, (this.cooldownUntil - Date.now()) / 1000)
          : null,
      connectStage: null, // host doesn't expose connect stages; the UI shows an honest indeterminate
      recording: this.recordingValue,
      maintenanceMessage: this.env.maintenanceMessage ?? null,
      maintenanceStartTime: this.env.maintenanceStartTime ?? null,
      maintenanceShowOnApp: this.env.maintenanceShowOnApp ?? null,
      windowsTest: this.env.windowsTest ?? null,
      serverTime: this.env.serverTime ?? null,
      serverTimeAt: this.serverTimeAt,
      bootStep,
      phaseSince: this.phaseEnteredAt,
      sessionSec,
      idleSec: this.idleSec,
      heldSec: this.heldSec,
      stream: this.streamValue,
      quality: this.qualityValue,
      latencyHistory: this.latencyHistory.map((r) => r.value),
      bitrateHistory: this.bitrateHistory.map((r) => r.value),
      settings: this.settingsValue,
      schedule: this.scheduleValue,
      recent,
      archive,
      earlier: { count: earlierMinutes > 0 ? 1 : 0, minutes: earlierMinutes },
      usedBase,
      totalMinutes: plan?.totalMinutes ?? 0,
      plan,
      pacePerDay: this.pacePerDay(),
      resetAt,
      now: new Date(),
      scenario: "mid",
      flags: {
        fastClock: false,
        nightPlan: plan?.isNightPlan ?? false,
        maintenance: this.env.maintenance ?? "none",
        updateAvailable: this.clientValue.latestVersion !== this.clientValue.version && this.clientValue.version !== "Unknown",
        queueNextBoot: false,
      },
      machine: { ...this.machineValue, rttMs: this.currentRttMs() },
      client: this.clientValue,
      caps: this.capsValue,
      capsKnown: this.capsKnown,
      timeLeftOverride: left,
      updatedAt: this.snap.updatedAt ?? new Date().toISOString(),
      logs: this.logsBuf,
      diagLogs: this.diagBuf,
    });
  }

  /* ——— local clock: timers move, numbers don't ——— */
  private tick(): void {
    if (this.disposed) return;
    // The window can be gone while this timer still runs (a closed page or a torn-down test
    // environment). There is nobody to tell then, so let the clock go.
    if (typeof document === "undefined") {
      this.dispose();
      return;
    }
    const next = this.build();
    this.state = next;
    // Every page draws itself again on this call. A laptop pays for it all day, so a
    // second that changes nothing, or that nobody can see, passes without one.
    const minute = (s: NovaState) => Math.floor(s.now.getTime() / 60_000);
    const minutesLeft = (s: NovaState) => Math.ceil(s.remaining - 1e-6);
    const ended = (s: NovaState) => justEnded(s.recent[0], s.now);
    if (
      (!document.hidden && showsSeconds(next)) ||
      next.snapshot.state !== this.told.snapshot.state ||
      next.night.isOpen !== this.told.night.isOpen ||
      minutesLeft(next) !== minutesLeft(this.told) ||
      ended(next) !== ended(this.told) ||
      minute(next) !== minute(this.told)
    ) {
      this.tell();
    }
  }
}

/* ————————————————————————————— helpers ——————————————————————————————— */

function toScheduleState(value: Partial<ScheduleState> | null | undefined): ScheduleState {
  const base = defaultSchedule();
  if (!value || typeof value !== "object") return base;
  return {
    enabled: value.enabled === true,
    mode: value.mode === "weekly" ? "weekly" : "once",
    time: typeof value.time === "string" ? value.time : base.time,
    date: typeof value.date === "string" ? value.date : null,
    days: Array.isArray(value.days)
      ? value.days.filter((day): day is number => typeof day === "number")
      : [],
    leadMinutes:
      typeof value.leadMinutes === "number" ? value.leadMinutes : base.leadMinutes,
    unusedMinutes:
      typeof value.unusedMinutes === "number" ? value.unusedMinutes : base.unusedMinutes,
    nextStartAt: typeof value.nextStartAt === "string" ? value.nextStartAt : null,
    nextReadyAt: typeof value.nextReadyAt === "string" ? value.nextReadyAt : null,
    startedByTimer: value.startedByTimer === true,
  };
}

function isLive(phase: SessionState): boolean {
  return phase === "Streaming" || phase === "KeepAlive";
}

/** A clock or a countdown runs on the pages: time streamed or kept on, time to connect, cooldown. */
function showsSeconds(s: NovaState): boolean {
  return isLive(s.snapshot.state) || s.snapshot.state === "Ready" || s.cooldownSecLeft != null;
}

function isRestorableSnapshot(value: unknown): value is HostSnapshotWire {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const snapshot = value as Partial<HostSnapshotWire>;
  return typeof snapshot.state === "string" && snapshot.state.length > 0 && snapshot.state !== "LoggedOut";
}

function isPlanWire(value: unknown): value is PlanWire {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const plan = value as Partial<PlanWire>;
  return typeof plan.planName === "string" && typeof plan.totalMinutes === "number";
}

function parsedTimestamp(value: unknown): number | null {
  if (typeof value !== "string" || value.length === 0) return null;
  const timestamp = Date.parse(value);
  return Number.isFinite(timestamp) ? timestamp : null;
}

/** A host reply that explicitly refused the call (false or { ok: false }). */
function hostRejected(result: unknown): boolean {
  if (result === false) return true;
  return !!result && typeof result === "object" && (result as { ok?: unknown }).ok === false;
}

/** A missing or unparseable renewDate is unknown, never a fabricated date. */
function parseRenewDate(value: string | null | undefined): Date | null {
  if (typeof value !== "string" || value.trim().length === 0) return null;
  const parsed = new Date(value);
  return Number.isFinite(parsed.getTime()) ? parsed : null;
}

function isOlderTimestamp(next: unknown, current: unknown): boolean {
  const nextTime = parsedTimestamp(next);
  const currentTime = parsedTimestamp(current);
  return nextTime != null && currentTime != null && nextTime < currentTime;
}

function isNewerTimestamp(next: unknown, current: unknown): boolean {
  const nextTime = parsedTimestamp(next);
  const currentTime = parsedTimestamp(current);
  return nextTime != null && currentTime != null && nextTime > currentTime;
}

function isHostUpdateNewer(next: unknown, base: unknown): boolean {
  const nextTime = parsedTimestamp(next);
  if (nextTime == null) return false;
  const baseTime = parsedTimestamp(base);
  return baseTime == null || nextTime > baseTime;
}

/** Shape guard for a host `UiStreamSettings` payload (camelCase). Prevents a
 *  non-settings reply (e.g. `{ ok: true }` from an older host) from poisoning
 *  the UI's settings state. */
function isStreamSettingsWire(x: unknown): x is Partial<StreamSettings> {
  const s = x as Partial<StreamSettings> | null | undefined;
  return (
    !!s &&
    typeof s === "object" &&
    typeof s.preset === "string" &&
    typeof s.resolution === "string" &&
    typeof s.fps === "number" &&
    Number.isFinite(s.fps) &&
    s.fps > 0
  );
}

function isSpeedTestResult(x: unknown): x is import("@/bridge/types").SpeedTestResult {
  if (!x || typeof x !== "object" || Array.isArray(x)) return false;
  const r = x as Record<string, unknown>;
  if (
    ["verdict", "error", "startedAt", "completedAt"].some(
      (key) => typeof r[key] === "string" && String(r[key]).trim().length > 0,
    )
  ) {
    return true;
  }
  return [
    "latencyMs",
    "latencyMinMs",
    "latencyMaxMs",
    "jitterMs",
    "lossPercent",
    "downloadMbps",
    "uploadMbps",
  ].some((key) => typeof r[key] === "number" && Number.isFinite(r[key]));
}

function isCancellationText(value: unknown): boolean {
  return typeof value === "string" && /\b(?:cancel(?:led|ed|ling|ing|lation)?|abort(?:ed|ing)?)\b/i.test(value);
}

function isCancelledSpeedTestResult(x: unknown): boolean {
  if (!x || typeof x !== "object" || Array.isArray(x)) return false;
  const r = x as Record<string, unknown>;
  return isCancellationText(r.error) || isCancellationText(r.verdict);
}

function isUpdateCheckResult(x: unknown): x is UpdateCheckResult {
  if (!x || typeof x !== "object" || Array.isArray(x)) return false;
  const r = x as Record<string, unknown>;
  if (typeof r.available !== "boolean") return false;
  if (r.latestVersion != null && typeof r.latestVersion !== "string") return false;
  if (r.downloadUrl != null && typeof r.downloadUrl !== "string") return false;
  if (r.error != null && typeof r.error !== "string") return false;
  if (
    r.progress != null &&
    (typeof r.progress !== "number" || !Number.isFinite(r.progress) || r.progress < 0 || r.progress > 100)
  ) {
    return false;
  }
  return true;
}

const SPEED_TEST_FAILED = "The speed test could not be completed.";

function errorMessage(e: unknown): string {
  if (e instanceof Error) return e.message;
  if (typeof e === "string") return e;
  try {
    return JSON.stringify(e);
  } catch {
    return String(e);
  }
}

/** Login-family failures surface in the form — show the host's real message. */
function loginErrorMessage(e: unknown): string {
  return errorMessage(e);
}

function toRecording(w: RecordingStatus | null | undefined): RecordingStatus | null {
  if (!w) return null;
  return {
    state: w.state ?? "Idle",
    filePath: w.filePath ?? null,
    elapsedMs: w.elapsedMs ?? 0,
    width: w.width ?? 0,
    height: w.height ?? 0,
    fps: w.fps ?? 0,
    bitrateKbps: w.bitrateKbps ?? 0,
    hardware: w.hardware ?? false,
    audio: w.audio ?? "none",
    warning: w.warning ?? null,
    error: w.error ?? null,
    processCpuPercent: w.processCpuPercent ?? 0,
    workingSetBytes: w.workingSetBytes ?? 0,
    diskFreeBytes: w.diskFreeBytes ?? 0,
    fileBytes: w.fileBytes ?? 0,
  };
}

function toPlan(w: PlanWire | null | undefined): PlanSnapshot {
  return {
    accountName: w?.accountName ?? null,
    accountLastName: w?.accountLastName ?? null,
    accountEmail: w?.accountEmail ?? null,
    accountLocation: w?.accountLocation ?? null,
    emailVerified: w?.emailVerified ?? false,
    accountInactive: w?.accountInactive ?? false,
    vmId: w?.vmId ?? null,
    planName: w?.planName ?? "Unknown plan",
    subscriptionStatus: w?.subscriptionStatus ?? null,
    renewDate: w?.renewDate ?? null,
    totalMinutes: w?.totalMinutes ?? 0,
    usedMinutes: w?.usedMinutes ?? 0,
    leftMinutes: w?.leftMinutes ?? 0,
    daysLeft: w?.daysLeft ?? 0,
    isNightPlan: w?.isNightPlan ?? false,
    isBasic: w?.isBasic ?? false,
    isPaid: w?.isPaid ?? false,
  };
}

function toRecord(w: SessionRecordWire): SessionRecord {
  return {
    id: w?.id ?? `h-${w?.start ?? "0"}`,
    start: new Date(w?.start ?? Date.now()),
    minutes: w?.minutes ?? 0,
    held: w?.held ?? 0,
    heldSpans: w?.heldSpans,
    ended: w?.ended ?? "you",
    kind: w?.kind ?? "stream",
    bytesDown: w?.bytesDown ?? 0,
    bytesUp: w?.bytesUp ?? 0,
    settings: w?.settings ?? null,
    error: w?.error ?? null,
    avgPingMs: w?.avgPingMs ?? null,
  };
}

function toLogLine(w: LogLineWire): LogLine {
  return {
    t: w?.t ? new Date(w.t) : new Date(),
    level: w?.level ?? "info",
    msg: w?.msg ?? "",
  };
}

function reportToLines(d: DiagnosticsReport): LogLine[] {
  if (d?.lines?.length) return d.lines.map(toLogLine);
  if (d?.text) return d.text.split("\n").map((msg) => ({ t: new Date(), level: "info" as const, msg }));
  return [];
}
