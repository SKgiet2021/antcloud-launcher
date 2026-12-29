import {
  BOOT_STEPS,
  CLIPBOARD_HOTKEY,
  READY_WINDOW_S,
  type ClientInfo,
  type ClipboardCommand,
  type DevFlags,
  type ErrorReason,
  type MachineInfo,
  type PlanSnapshot,
  type RecordingRequest,
  type Scenario,
  type ScheduleConfig,
  type ScheduleState,
  type SessionController,
  type SessionRecord,
  type SessionSnapshot,
  type SessionState,
  type StreamPreset,
  type StreamSettings,
  type StreamStatus,
} from "./types";
import {
  HOST_CAPS,
  assembleState,
  defaultSchedule,
  defaultSettings,
  nightWindow,
  videoDims,
  type BridgeMode,
  type NovaEvent,
  type NovaState,
} from "./assemble";
import { daysUntil, seeded } from "./format";

/* Shared runtime surface — types and gauge math live in assemble.ts so the
   host controller renders from the exact same logic. Re-exported here for the
   modules that imported them from the mock. Preset VALUES are NOT shared: the
   mock is the only UI-side stand-in for the host and owns its own demo table
   (DEMO_PRESETS) below. */
export { HOST_CAPS, videoDims } from "./assemble";
export type { NovaEvent, NovaState } from "./assemble";
export { defaultSettings } from "./assemble";

/* Demo-only preset values (mirror of Core.Models.StreamPresets for offline
   demo mode). The shipped UI never uses this table — in host mode it asks the
   host via settings.applyPreset and adopts the host's values. */
const DEMO_PRESETS: Record<StreamPreset, Partial<StreamSettings>> = {
  Competitive: {
    resolution: "P720",
    fps: 240,
    bitrateKbps: 50000,
    codec: "H264",
    decoder: "Hardware",
    vsync: false,
    framePacing: false,
    hdr: false,
    yuv444: false,
  },
  LowLatency: {
    resolution: "P1080",
    fps: 120,
    bitrateKbps: 30000,
    codec: "Hevc",
    decoder: "Hardware",
    vsync: false,
    framePacing: true,
    hdr: false,
    yuv444: false,
  },
  Balanced: {
    resolution: "P1080",
    fps: 60,
    bitrateKbps: 20000,
    codec: "Auto",
    decoder: "Auto",
    vsync: false,
    framePacing: true,
    hdr: false,
    yuv444: false,
  },
  Quality: {
    resolution: "P1440",
    fps: 60,
    bitrateKbps: 40000,
    codec: "Hevc",
    decoder: "Auto",
    vsync: true,
    framePacing: true,
    hdr: false,
    yuv444: false,
  },
  FourKHdr: {
    resolution: "P2160",
    fps: 60,
    bitrateKbps: 80000,
    codec: "Hevc",
    decoder: "Hardware",
    vsync: true,
    framePacing: true,
    hdr: true,
    yuv444: false,
  },
  Custom: {},
};

/* —————————————————————————————— sample data ——————————————————————————————— */

const RECENT_SHAPE = [
  { minutes: 108, held: 0, ended: "you" as const },
  { minutes: 151, held: 0, ended: "idle" as const },
  { minutes: 46, held: 0, ended: "you" as const },
  { minutes: 192, held: 65, ended: "kept" as const },
  { minutes: 58, held: 0, ended: "idle" as const },
];
/** Hours before now for the five recent sessions. */
const RECENT_HOURS_AGO = [8.1, 21.2, 26.7, 44.0, 47.3];

const ARCHIVE_DURS = [62, 34, 48, 25, 55, 40, 38, 52, 44, 30, 58, 36, 36];
const ARCHIVE_ENDS = ["you", "idle", "you", "kept", "you", "idle", "you", "kept", "you", "idle", "you", "you", "error"] as const;
const ARCHIVE_HOLD = [0, 0, 0, 12, 0, 0, 0, 20, 0, 0, 0, 0, 0];
const ARCHIVE_EXTRA_DURS = [110, 95, 88, 120, 76, 102, 85, 94, 68, 111, 152];
const ARCHIVE_BRIEF_DURS = [140, 90, 125, 88, 150, 102, 118, 134, 122, 96, 142, 92, 85];

interface ScenarioSeed {
  total: number;
  recentDurs: number;
  earlier: { count: number; minutes: number };
  archiveDurs: number[];
  resetInDays: number;
  pace: number;
}

const SCENARIOS: Record<Scenario, ScenarioSeed> = {
  // The selected design frame: 2,400 plan minutes = 555 recent + 558 earlier + 1,287 left.
  mid: { total: 2400, recentDurs: 555, earlier: { count: 13, minutes: 558 }, archiveDurs: ARCHIVE_DURS, resetInDays: 6, pace: 79 },
  // 186 left, inside the reserve.
  low: { total: 2400, recentDurs: 555, earlier: { count: 24, minutes: 1659 }, archiveDurs: [...ARCHIVE_DURS, ...ARCHIVE_EXTRA_DURS], resetInDays: 6, pace: 79 },
  // A fresh plan, nothing spent yet.
  fresh: { total: 2400, recentDurs: 0, earlier: { count: 0, minutes: 0 }, archiveDurs: [], resetInDays: 25, pace: 0 },
  // The product brief's sample numbers: 8,761 min left of a 180 h plan, 29 days to renewal.
  brief: { total: 10800, recentDurs: 555, earlier: { count: 13, minutes: 1484 }, archiveDurs: ARCHIVE_BRIEF_DURS, resetInDays: 29, pace: 79 },
};

const delay = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/* —————————————————————————————— controller ——————————————————————————————— */

const START_MS = 600;
const STEP_MS = 1250;
const STAGE_MS = [700, 800, 900, 800];
const WARNINGS = [15, 10, 5, 1];

export class MockSessionController implements SessionController {
  private listeners = new Set<() => void>();
  private eventCbs = new Set<(e: NovaEvent) => void>();
  private timer: ReturnType<typeof setInterval> | null = null;
  private eventQ: NovaEvent[] = [];

  private phase: SessionState = "LoggedOut";
  private phaseAt = Date.now();
  private error: ErrorReason | null = null;
  private keepAlive = false;
  private startedAt: Date | null = null;
  /** Monotonic suffix so two records never share an id, even when a kept-warm
   *  session resumes under the same startedAt. */
  private sessionSeq = 0;

  private settings: StreamSettings = defaultSettings();
  private schedule: ScheduleState = defaultSchedule();
  private scenario: Scenario = "mid";
  readonly mode: BridgeMode = "mock";
  private flags: DevFlags = {
    fastClock: false,
    nightPlan: false,
    maintenance: "none",
    updateAvailable: false,
    queueNextBoot: false,
  };

  private total = 2400;
  private usedBase = 0;
  private recent: SessionRecord[] = [];
  private archive: SessionRecord[] = [];
  private earlier = { count: 0, minutes: 0 };
  private pace = 0;
  private resetAt = new Date();
  private sessionSec = 0;
  private idleSec = 0;
  private heldSec = 0;
  private bootStep = 0;
  private phaseSince = Date.now();
  private queuePosition: number | null = null;
  private queueEtaSec: number | null = null;
  private readySecLeft: number | null = null;
  private cooldownSecLeft: number | null = null;
  private connectStage: number | null = null;
  private stream: StreamStatus | null = null;
  private latencyHistory: number[] = [];
  private bitrateHistory: number[] = [];
  private leavePrompt = false;
  private holdAtRisk = false;
  private miniStream = false;
  private vmIp: string | null = null;
  private firedWarnings = new Set<number>();
  /** Public per the SessionController contract. */
  plan: PlanSnapshot | null = null;
  private expectedOtp = "000000";
  private lastMetricsAt = 0;
  private client: ClientInfo = {
    version: "1.4.2",
    latestVersion: "1.5.0",
    path: "C:\\Program Files\\Antcloud\\nova.exe",
    hash: "9F2C·44A1·88D3·B7E0",
    updating: false,
    updateProgress: null,
  };
  private machine: MachineInfo = {
    name: "Workstation",
    region: "India",
    rttMs: 18,
    ip: "10.242.1.35",
    spec: "8 vcpu · 16 gb · rtx-a4000",
  };

  state: NovaState;

  constructor() {
    this.reseed("mid");
    this.state = this.build();
    this.timer = setInterval(() => this.tick(), 250);
  }

  dispose() {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /* ——— contract surface ——— */

  get snapshot(): SessionSnapshot {
    return this.state.snapshot;
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  on(cb: (e: NovaEvent) => void): () => void {
    this.eventCbs.add(cb);
    return () => this.eventCbs.delete(cb);
  }

  private emitEvent(e: NovaEvent) {
    this.eventQ.push(e);
    this.eventCbs.forEach((cb) => cb(e));
  }

  async loginWithRefresh(): Promise<PlanSnapshot> {
    await delay(1100);
    this.plan = this.buildPlan();
    this.phase = "Idle";
    this.error = null;
    this.emit();
    return this.plan;
  }

  async login(email: string, password: string): Promise<PlanSnapshot> {
    await delay(800);
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim()))
      throw new Error("Enter a valid email address.");
    if (password.length < 4) throw new Error("Passwords are at least 4 characters.");
    if (password.toLowerCase() === "wrong")
      throw new Error("Sign-in failed — that password didn't match.");
    this.plan = this.buildPlan();
    this.phase = "Idle";
    this.error = null;
    this.emit();
    return this.plan;
  }

  async forgotPassword(email: string): Promise<void> {
    await delay(600);
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim()))
      throw new Error("Enter a valid email address.");
  }

  async sendOtp(phone: string): Promise<void> {
    await delay(750);
    if (phone.replace(/\D/g, "").length < 8) throw new Error("Enter the full phone number.");
  }

  async loginWithOtp(_phone: string, otp: string): Promise<PlanSnapshot> {
    await delay(650);
    if (otp !== this.expectedOtp)
      throw new Error("That code didn't match. The demo code is 000000.");
    this.plan = this.buildPlan();
    this.phase = "Idle";
    this.error = null;
    this.emit();
    return this.plan;
  }

  async logout(): Promise<void> {
    this.phase = "LoggedOut";
    this.plan = null;
    this.error = null;
    this.vmIp = null;
    this.keepAlive = false;
    this.sessionSec = 0;
    this.heldSec = 0;
    this.idleSec = 0;
    this.startedAt = null;
    this.stream = null;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.leavePrompt = false;
    this.holdAtRisk = false;
    this.emit();
  }

  async start(options: { settings: StreamSettings; keepAlive: boolean }): Promise<void> {
    if (this.phase !== "Idle" && this.phase !== "Error" && this.phase !== "Cooldown") return;
    if (!this.plan) {
      this.fail("planRequired");
      return;
    }
    if (this.flags.maintenance === "full") {
      this.fail("maintenanceFull");
      return;
    }
    if (this.flags.nightPlan && !this.nightF().isOpen) return; // UI keeps the switch disabled
    if (this.remainingF() <= 1) {
      this.fail("planover");
      return;
    }
    this.settings = options.settings;
    this.keepAlive = options.keepAlive;
    this.sessionSec = 0;
    this.heldSec = 0;
    this.idleSec = 0;
    this.startedAt = null;
    this.vmIp = null;
    this.bootStep = 0;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.leavePrompt = false;
    this.holdAtRisk = false;
    this.firedWarnings.clear();
    this.error = null;
    if (this.flags.queueNextBoot) {
      this.queuePosition = 3;
      this.queueEtaSec = 12;
    } else {
      this.queuePosition = null;
      this.queueEtaSec = null;
    }
    this.phase = "Starting";
    this.phaseAt = Date.now();
    this.emit();
  }

  async connect(_settings: StreamSettings): Promise<void> {
    if (this.phase !== "Ready" && this.phase !== "KeepAlive") return;
    this.phase = "Connecting";
    this.phaseAt = Date.now();
    this.connectStage = 0;
    this.stream = null;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.leavePrompt = false;
    this.holdAtRisk = false;
    this.lastMetricsAt = 0;
    this.emit();
  }

  async enableKeepAlive(settings: StreamSettings): Promise<void> {
    this.settings = settings;
    this.keepAlive = true;
    if (this.phase === "Ready") {
      this.phase = "KeepAlive";
      this.phaseAt = Date.now();
      this.startedAt = this.startedAt ?? new Date();
      this.idleSec = 0;
    }
    this.emit();
  }

  async disconnect(): Promise<void> {
    if (this.phase === "Streaming") {
      if (this.keepAlive) {
        this.phase = "KeepAlive";
        this.phaseAt = Date.now();
        this.idleSec = 0;
        this.stream = null;
        this.emit();
      } else {
        this.stopFlow("you");
      }
      return;
    }
    if (this.phase === "KeepAlive") {
      this.stopFlow("kept");
    }
  }

  async startRecording(_request?: RecordingRequest): Promise<void> {
    /* The demo has no encoder; the Mission Control panel stays hidden. */
  }

  async pauseRecording(): Promise<void> {}

  async resumeRecording(): Promise<void> {}

  async stopRecording(): Promise<void> {}

  async takeScreenshot(_format?: "PNG" | "JPEG"): Promise<string | null> {
    return null;
  }

  async stop(): Promise<void> {
    if (
      this.phase === "Starting" ||
      this.phase === "Booting" ||
      this.phase === "Ready" ||
      this.phase === "Connecting" ||
      this.phase === "Streaming"
    ) {
      this.stopFlow("you");
      return;
    }
    if (this.phase === "KeepAlive") {
      this.stopFlow("kept");
      return;
    }
    if (this.phase === "Error") {
      this.clearError();
      return;
    }
    if (this.phase === "Cooldown") {
      this.phase = "Idle";
      this.cooldownSecLeft = null;
      this.emit();
    }
  }

  async resolveLeave(keep: boolean): Promise<boolean> {
    if (this.phase !== "KeepAlive") return false;
    this.leavePrompt = false;
    this.holdAtRisk = false;
    if (keep) {
      this.keepAlive = true;
      this.idleSec = 0;
      this.phaseAt = Date.now();
      this.emit();
      return true;
    }
    this.stopFlow("you");
    return true;
  }

  async hideStream(): Promise<boolean> {
    if (this.phase !== "Streaming") return false;
    this.keepAlive = true;
    this.phase = "KeepAlive";
    this.phaseAt = Date.now();
    this.startedAt = this.startedAt ?? new Date();
    this.idleSec = 0;
    this.stream = null;
    this.lastMetricsAt = 0;
    this.leavePrompt = true;
    this.holdAtRisk = true;
    this.emit();
    return true;
  }

  async setMiniStream(on: boolean): Promise<void> {
    if (this.phase !== "Streaming") throw new Error("There is no stream to make small.");
    this.miniStream = on;
    this.emit();
  }

  async saveReplay(): Promise<void> {
    if (this.phase !== "Streaming") throw new Error("There is no stream to save a replay from.");
    if (!this.settings.instantReplay) throw new Error("Instant replay is off. Turn it on in Settings, Recording.");
  }

  createClipboardPasteCommand(text?: string): ClipboardCommand {
    return { hotkey: CLIPBOARD_HOTKEY, text };
  }

  /** Demo stand-in for session.importSaved — the mock always has a "token". */
  importSaved(): Promise<PlanSnapshot> {
    return this.loginWithRefresh();
  }

  /** Demo stand-in for the host's clipboard.paste — always succeeds. */
  async pasteToVm(text?: string): Promise<{ ok: boolean; message?: string }> {
    return { ok: true, message: text ? "Staged (demo) — press the hotkey inside the VM." : "Nothing to stage." };
  }

  /** Demo stand-ins for the native shell actions — the UI gates the copy. */
  openPlans(): void {
    /* demo: the info toast on the calling screen carries the message */
  }

  openSupport(): void {
    /* demo: the info toast on the calling screen carries the message */
  }

  openSignup(): void {
    /* demo: the info toast on the calling screen carries the message */
  }

  /* ——— Antcloud runtime surface ——— */

  toggleKeepAlive(): void {
    if (this.phase === "KeepAlive") {
      this.stopFlow("kept");
      return;
    }
    if (this.phase === "Streaming") {
      this.keepAlive = true;
      this.phase = "KeepAlive";
      this.phaseAt = Date.now();
      this.startedAt = this.startedAt ?? new Date();
      this.idleSec = 0;
      this.stream = null;
      this.lastMetricsAt = 0;
      this.leavePrompt = true;
      this.holdAtRisk = true;
      this.emit();
      return;
    }
    this.keepAlive = !this.keepAlive;
    this.emit();
  }

  setKeepAlive(enabled: boolean): void {
    this.keepAlive = enabled;
    this.emit();
  }

  setSettings(patch: Partial<StreamSettings>): Promise<boolean> {
    this.settings = { ...this.settings, ...patch };
    this.emit();
    return Promise.resolve(true);
  }

  setSchedule(config: ScheduleConfig): Promise<ScheduleState> {
    this.schedule = { ...config, days: [...config.days], nextStartAt: null, nextReadyAt: null, startedByTimer: false };
    this.emit();
    return Promise.resolve({ ...this.schedule, days: [...this.schedule.days] });
  }

  skipNextStart(_readyAt: string, _undo = false): Promise<ScheduleState> {
    return Promise.resolve({ ...this.schedule, days: [...this.schedule.days] });
  }

  async applyPreset(p: StreamPreset): Promise<boolean> {
    if (!Object.prototype.hasOwnProperty.call(DEMO_PRESETS, p)) return false;
    const preset = DEMO_PRESETS[p];
    this.settings = { ...this.settings, ...preset, preset: p };
    this.emit();
    return true;
  }

  injectError(r: ErrorReason | null): void {
    if (r === null) {
      this.clearError();
      return;
    }
    this.fail(r);
  }

  clearError(): void {
    this.error = null;
    this.phase = "Idle";
    this.emit();
  }

  /** Dev jump: put the machine into any state with plausible data. */
  setState(input: SessionState): void {
    const canon = (["LoggedOut", "Idle", "Starting", "Booting", "Ready", "Connecting", "Streaming", "KeepAlive", "Cooldown", "Error"] as const).find(
      (x) => x.toLowerCase() === input.toLowerCase(),
    );
    if (!canon) return;
    const s: SessionState = canon;
    const now = Date.now();
    this.leavePrompt = false;
    this.holdAtRisk = false;
    switch (s) {
      case "LoggedOut":
        void this.logout();
        return;
      case "Idle":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "Idle";
        this.error = null;
        this.resetTransient();
        break;
      case "Starting":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "Starting";
        this.phaseAt = now;
        this.latencyHistory = [];
        this.bitrateHistory = [];
        break;
      case "Booting":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "Booting";
        this.phaseSince = Date.now();
        this.phaseAt = now - 2600;
        this.bootStep = 2;
        this.latencyHistory = [];
        this.bitrateHistory = [];
        break;
      case "Ready":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "Ready";
        this.phaseAt = now;
        this.readySecLeft = READY_WINDOW_S;
        this.bootStep = 4;
        this.vmIp = this.machine.ip;
        break;
      case "Connecting":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "Connecting";
        this.phaseAt = now - 1500;
        this.connectStage = 2;
        this.bootStep = 3;
        this.vmIp = this.machine.ip;
        this.latencyHistory = [];
        this.bitrateHistory = [];
        break;
      case "Streaming":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "Streaming";
        this.phaseAt = now;
        this.startedAt = new Date(now - 732_000);
        this.sessionSec = 732;
        this.heldSec = 0;
        this.vmIp = this.machine.ip;
        this.lastMetricsAt = 0;
        this.stream = null;
        this.latencyHistory = [];
        this.bitrateHistory = [];
        break;
      case "KeepAlive":
        this.plan = this.plan ?? this.buildPlan();
        this.phase = "KeepAlive";
        this.phaseAt = now;
        this.startedAt = new Date(now - 3_600_000);
        this.sessionSec = 3600;
        this.heldSec = 1840;
        this.idleSec = 1840;
        this.keepAlive = true;
        this.vmIp = this.machine.ip;
        break;
      case "Cooldown":
        this.plan = this.plan ?? this.buildPlan();
        this.resetTransient();
        this.phase = "Cooldown";
        this.cooldownSecLeft = 47;
        break;
      case "Error":
        this.plan = this.plan ?? this.buildPlan();
        this.fail(this.error ?? "vmissue");
        return;
    }
    this.emit();
  }

  setFlag(patch: Partial<DevFlags>): void {
    this.flags = { ...this.flags, ...patch };
    this.emit();
  }

  setScenario(s: Scenario): void {
    this.scenario = s;
    const loggedOut = this.phase === "LoggedOut";
    this.reseed(s);
    if (!loggedOut) {
      this.plan = this.buildPlan();
      this.phase = "Idle";
    }
    this.resetTransient();
    this.emit();
  }

  checkUpdate(): Promise<import("@/bridge/types").UpdateCheckResult | null> {
    return Promise.resolve(null);
  }

  openUpdate(): void {
    /* demo: nothing to download */
  }

  downloadUpdate(): Promise<import("@/bridge/types").UpdateDownloadResult> {
    return Promise.resolve({ ok: false, error: "Updates are not available in demo mode." });
  }

  closeApp(): void {
    window.close();
  }

  exportDiagnostics(): Promise<import("@/bridge/types").DiagnosticsExportResult> {
    return Promise.resolve({ ok: true, path: "Antcloud-diagnostics-demo.zip" });
  }

  async runSpeedTest(
    onProgress?: (p: import("@/bridge/types").SpeedTestProgress) => void,
  ): Promise<import("@/bridge/types").SpeedTestResult> {
    // Synthesised, clearly demo-shaped numbers — no network is touched.
    const samples: number[] = [];
    for (let i = 0; i < 20; i++) {
      samples.push(52 + Math.round(Math.random() * 9));
      onProgress?.({ stage: "latency", fraction: (i + 1) / 20, detail: `${i + 1}/20 replies` });
      await new Promise((r) => setTimeout(r, 60));
    }
    onProgress?.({ stage: "download", fraction: 0.5, detail: "demo" });
    await new Promise((r) => setTimeout(r, 240));
    onProgress?.({ stage: "done", fraction: 1, detail: "good" });
    return {
      latencyMs: 55,
      latencyMinMs: 52,
      latencyMaxMs: 61,
      jitterMs: 4.1,
      lossPercent: 0,
      downloadMbps: 48.2,
      uploadMbps: 12.6,
      samples,
      suggested: { bitrateKbps: 20000, resolution: "1080", fps: 120 },
      verdict: "good",
    };
  }

  lastSpeedTest(): Promise<import("@/bridge/types").SpeedTestResult | null> {
    return Promise.resolve(null);
  }

  cancelSpeedTest(): void {
    /* nothing to cancel in the demo */
  }

  runUpdate(): void {
    if (this.client.updating) return;
    this.client = { ...this.client, updating: true, updateProgress: 0 };
    this.emit();
  }

  refreshPlan(): void {
    this.plan = this.buildPlan();
    this.emit();
  }

  /* ——— internals ——— */

  private reseed(s: Scenario) {
    const seed = SCENARIOS[s];
    this.total = seed.total;
    this.pace = seed.pace;
    this.earlier = { ...seed.earlier };
    const now = new Date();
    this.resetAt = (() => {
      const d = new Date(now);
      d.setDate(d.getDate() + seed.resetInDays);
      d.setHours(9, 0, 0, 0);
      return d;
    })();
    // Recent sessions: the design's five, placed relative to today.
    this.recent = RECENT_SHAPE.map((shape, i) => ({
      id: `s${5 - i}`,
      start: new Date(now.getTime() - RECENT_HOURS_AGO[i] * 3_600_000),
      minutes: shape.minutes,
      held: shape.held,
      ended: shape.ended,
      kind: "stream" as const,
    }));
    // Archive rows fold up to the "earlier" aggregate.
    const rnd = seeded(s.length * 977 + seed.earlier.count * 31 + 7);
    this.archive = seed.archiveDurs.map((minutes, i) => ({
      id: `a${i}`,
      start: new Date(now.getTime() - (2.6 + i * (11 / Math.max(1, seed.archiveDurs.length)) + rnd() * 0.4) * 86_400_000),
      minutes,
      held: ARCHIVE_HOLD[i % ARCHIVE_HOLD.length],
      ended: ARCHIVE_ENDS[i % ARCHIVE_ENDS.length],
      kind: "stream" as const,
    }));
    this.usedBase = this.recent.reduce((t, r) => t + r.minutes, 0) + this.earlier.minutes;
  }

  private resetTransient() {
    this.sessionSec = 0;
    this.heldSec = 0;
    this.idleSec = 0;
    this.startedAt = null;
    this.bootStep = 0;
    this.connectStage = null;
    this.readySecLeft = null;
    this.cooldownSecLeft = null;
    this.queuePosition = null;
    this.queueEtaSec = null;
    this.stream = null;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.leavePrompt = false;
    this.holdAtRisk = false;
    this.firedWarnings.clear();
    this.vmIp = null;
  }

  private remainingF(): number {
    return Math.max(0, this.total - this.usedBase - this.sessionSec / 60);
  }

  private nightF(): { isOpen: boolean; nextOpen: string | null } {
    return nightWindow(new Date(), this.flags.nightPlan);
  }

  private buildPlan(): PlanSnapshot {
    const used = this.usedBase + Math.floor(this.sessionSec / 60);
    const left = Math.max(0, this.total - used);
    return {
      planName: "Supultimate",
      subscriptionStatus: "active",
      renewDate: this.resetAt.toISOString(),
      totalMinutes: this.total,
      usedMinutes: used,
      leftMinutes: left,
      daysLeft: Math.max(0, daysUntil(this.resetAt, new Date())),
      isNightPlan: this.flags.nightPlan,
      isBasic: false,
      isPaid: true,
    };
  }

  private fail(r: ErrorReason) {
    this.error = r;
    this.phase = "Error";
    this.emit();
  }

  private toBooting() {
    this.phase = "Booting";
    this.phaseAt = Date.now();
    this.bootStep = 0;
    this.emit();
  }

  private toReady() {
    this.phase = "Ready";
    this.phaseAt = Date.now();
    this.readySecLeft = READY_WINDOW_S;
    this.bootStep = 4;
    this.vmIp = this.machine.ip;
    this.leavePrompt = false;
    this.holdAtRisk = false;
    this.emitEvent({ type: "boot-done" });
    this.emit();
  }

  private toStreaming() {
    this.phase = "Streaming";
    this.phaseAt = Date.now();
    this.connectStage = null;
    this.startedAt = this.startedAt ?? new Date();
    this.lastMetricsAt = 0;
    this.stream = null;
    this.latencyHistory = [];
    this.bitrateHistory = [];
    this.leavePrompt = false;
    this.holdAtRisk = false;
    this.miniStream = false;
    this.emitEvent({ type: "stream-started" });
    this.emit();
  }

  private expireReady() {
    // "VM shut down to save resources."
    this.stopFlow("you", true);
    this.emitEvent({ type: "ready-expired" });
  }

  private planOver() {
    this.stopFlow("plan");
    this.emitEvent({ type: "planover" });
  }

  private stopFlow(ended: "you" | "kept" | "plan", quiet = false) {
    if (this.sessionSec > 0) {
      const minutes = Math.max(1, Math.round(this.sessionSec / 60));
      const held = Math.min(minutes, Math.round(this.heldSec / 60));
      const record: SessionRecord = {
        id: `live-${this.startedAt?.getTime() ?? Date.now()}-${++this.sessionSeq}`,
        start: this.startedAt ?? new Date(Date.now() - this.sessionSec * 1000),
        minutes,
        held,
        ended: held > 0 ? "kept" : ended,
        kind: "stream",
      };
      const next = [record, ...this.recent];
      const overflow = next.slice(5);
      this.recent = next.slice(0, 5);
      if (overflow.length > 0) {
        this.earlier = {
          count: this.earlier.count + overflow.length,
          minutes: this.earlier.minutes + overflow.reduce((t, s) => t + s.minutes, 0),
        };
      }
      this.archive = [record, ...this.archive].slice(0, 40);
      // The live seconds become recorded minutes, so the total stays exact.
      this.usedBase += minutes;
    }
    this.resetTransient();
    this.keepAlive = false;
    this.cooldownSecLeft = 58 + (Math.floor(Date.now() / 1000) % 31); // 45–90 s window
    this.phase = "Cooldown";
    this.phaseAt = Date.now();
    if (!quiet) this.emit();
    else this.emit();
  }

  private checkPlan() {
    const remaining = this.remainingF();
    const c = Math.ceil(remaining - 1e-6);
    for (const t of WARNINGS) {
      if (remaining > 0 && c <= t && !this.firedWarnings.has(t)) {
        this.firedWarnings.add(t);
        this.emitEvent({ type: "warning", minutes: t });
      }
    }
    if (remaining <= 0) this.planOver();
  }

  private updateMetrics() {
    const spike = Math.random() < 0.07;
    const latency = spike ? 28 + Math.round(Math.random() * 16) : 15 + Math.round(Math.random() * 6);
    const bitrate = 24800 + Math.round((Math.random() - 0.5) * 1800);
    const dims = videoDims(this.settings);
    this.stream = {
      incomingFps: 59 + Math.round(Math.random()),
      decodingFps: 59 + Math.round(Math.random()),
      latencyMs: latency,
      latencyVarianceMs: 2 + Math.round(Math.random() * 4),
      bitrateKbps: bitrate,
      audioChannels:
        this.settings.audio === "Stereo" ? 2 : this.settings.audio === "Surround51" ? 6 : 8,
      videoWidth: dims.w,
      videoHeight: dims.h,
      videoFps: this.settings.fps,
      firstVideoPacket: true,
      connectionStatus: 4,
    };
    this.latencyHistory = [...this.latencyHistory, latency].slice(-120);
    this.bitrateHistory = [...this.bitrateHistory, Math.round(bitrate / 1000)].slice(-120);
    this.machine = { ...this.machine, rttMs: 15 + Math.round(Math.random() * 6) };
  }

  private build(): NovaState {
    return assembleState({
      mode: this.mode,
      launcherVersion: "0.16.1 (demo)",
      demo: true,
      hydrated: true,
      phase: this.phase,
      error: this.error,
      keepAlive: this.keepAlive,
      vmIp: this.vmIp,
      queuePosition: this.queuePosition,
      queueEtaSec: this.queueEtaSec,
      readySecLeft: this.readySecLeft,
      cooldownSecLeft: this.cooldownSecLeft,
      connectStage: this.connectStage,
      recording: null,
      maintenanceMessage: null,
      maintenanceStartTime: null,
      maintenanceShowOnApp: null,
      windowsTest: null,
      serverTime: null,
      bootStep: this.bootStep,
      phaseSince: this.phaseSince - (this.flags.slowStart ? 130_000 : 0),
      sessionSec: this.sessionSec,
      idleSec: this.idleSec,
      heldSec: this.heldSec,
      stream: this.stream,
      latencyHistory: this.latencyHistory,
      bitrateHistory: this.bitrateHistory,
      settings: this.settings,
      schedule: this.schedule,
      recent: this.recent,
      archive: this.archive,
      leavePrompt: this.leavePrompt,
      holdAtRisk: this.holdAtRisk,
      miniStream: this.miniStream,
      streamFailure: this.flags.streamFailure ?? null,
      earlier: this.earlier,
      usedBase: this.usedBase,
      totalMinutes: this.total,
      plan: this.plan,
      pacePerDay: this.pace,
      resetAt: this.resetAt,
      now: new Date(),
      scenario: this.scenario,
      flags: this.flags,
      machine: this.machine,
      client: this.client,
      caps: HOST_CAPS,
      capsKnown: true,
      timeLeftOverride: null,
      updatedAt: new Date().toISOString(),
      logs: [],
      diagLogs: [],
    });
  }

  /* ——— master clock ——— */

  private tick() {
    const real = Date.now();
    const elapsed = real - this.phaseAt;
    const speed = this.flags.fastClock ? 24 : 1;
    const dtSim = 0.25 * speed;
    let dirty = false;

    switch (this.phase) {
      case "Starting":
        if (elapsed >= START_MS) this.toBooting();
        break;
      case "Booting": {
        if (this.queuePosition != null && this.queuePosition > 0) {
          this.queueEtaSec = Math.max(0, (this.queueEtaSec ?? 0) - 0.25);
          if (elapsed >= 4000) {
            this.phaseAt = real;
            this.queuePosition = this.queuePosition - 1;
            if (this.queuePosition === 0) {
              this.queuePosition = null;
              this.queueEtaSec = null;
            }
          }
          dirty = true;
        } else {
          const step = Math.min(4, Math.floor(elapsed / STEP_MS));
          if (step !== this.bootStep) {
            this.bootStep = step;
            dirty = true;
            if (step >= 4) this.toReady();
          }
        }
        break;
      }
      case "Ready": {
        const left = READY_WINDOW_S - elapsed / 1000;
        const shown = Math.max(0, left);
        if (shown !== this.readySecLeft) {
          this.readySecLeft = shown;
          dirty = true;
        }
        if (left <= 0) this.expireReady();
        break;
      }
      case "Connecting": {
        let acc = 0;
        let stage = 4;
        for (let i = 0; i < STAGE_MS.length; i++) {
          acc += STAGE_MS[i];
          if (elapsed < acc) {
            stage = i;
            break;
          }
        }
        if (stage !== this.connectStage) {
          this.connectStage = stage;
          dirty = true;
        }
        if (stage >= 4) this.toStreaming();
        break;
      }
      case "Streaming": {
        this.sessionSec += dtSim;
        if (this.keepAlive) this.heldSec += dtSim;
        if (real - this.lastMetricsAt >= 1000) {
          this.lastMetricsAt = real;
          this.updateMetrics();
        }
        this.checkPlan();
        dirty = true;
        break;
      }
      case "KeepAlive": {
        this.sessionSec += dtSim;
        this.heldSec += dtSim;
        this.idleSec += dtSim;
        this.checkPlan();
        dirty = true;
        break;
      }
      case "Cooldown": {
        const left = (this.cooldownSecLeft ?? 0) - dtSim;
        this.cooldownSecLeft = Math.max(0, left);
        dirty = true;
        if (left <= 0) {
          this.phase = "Idle";
          this.cooldownSecLeft = null;
          this.emitEvent({ type: "cooldown-done" });
        }
        break;
      }
      default:
        break;
    }

    if (this.client.updating) {
      const p = Math.min(100, (this.client.updateProgress ?? 0) + 6);
      if (p >= 100) {
        this.client = { ...this.client, updating: false, version: this.client.latestVersion, updateProgress: null };
        this.flags = { ...this.flags, updateAvailable: false };
        this.emitEvent({ type: "update-done" });
      } else {
        this.client = { ...this.client, updateProgress: p };
      }
      dirty = true;
    }

    if (dirty) this.emit();
  }

  private emit() {
    this.state = this.build();
    this.listeners.forEach((l) => l());
  }
}

export const BOOT_STEP_NAMES = BOOT_STEPS;
