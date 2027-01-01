/* ————————————————————————————————————————————————————————————————————————————
   Antcloud typed contract. The SessionController surface is the backend contract;
   everything below the marker line is launcher-side runtime state the mock
   provides so the UI can render every screen and state.
   ———————————————————————————————————————————————————————————————————————————— */

export type SessionState =
  | "LoggedOut"
  | "Idle"
  | "Starting"
  | "Booting"
  | "Ready"
  | "Connecting"
  | "Streaming"
  | "KeepAlive"
  | "Cooldown"
  | "Error";

export interface PlanSnapshot {
  /** First name from /users/me, used for the rig label. */
  accountName?: string | null;
  accountLastName?: string | null;
  accountEmail?: string | null;
  accountLocation?: string | null;
  emailVerified?: boolean;
  accountInactive?: boolean;
  vmId?: number | null;
  planName: string;
  subscriptionStatus: string | null;
  renewDate: string | null;
  totalMinutes: number;
  usedMinutes: number;
  leftMinutes: number;
  daysLeft: number;
  isNightPlan: boolean;
  isBasic: boolean;
  isPaid: boolean;
}

export interface SessionSnapshot {
  state: SessionState;
  vmIp: string | null;
  queuePosition: number | null;
  /** Automatic capacity probes run so far while waiting for a host. */
  queueAttempt?: number | null;
  /** When the next automatic probe is due. */
  queueNextAttemptAt?: string | null;
  /** Last probe result, e.g. "all hosts busy". */
  queueLastResult?: string | null;
  timeLeftMinutes: number | null;
  /** When the PC began booting, ISO string, or null while off. Newer engines only. */
  onSince?: string | null;
  error: string | null;
  keepAliveEnabled: boolean;
  /** Host reports an existing VM session that may be resumed. */
  reconnectOffered?: boolean;
  /** Ctrl+F9 hid the stream; the user must choose keep or stop. */
  leavePrompt?: boolean;
  /** Held without an attached stream; the VM may stop within about a minute. */
  holdAtRisk?: boolean;
  /** A start waits until the previous session has ended. */
  startWaits?: boolean;
  /** The hidden stream that holds the PC is a tiny one, so it uses hardly any data. */
  holdIsSmall?: boolean;
  /** No stream is open at all, not even a hidden one: only the app keeps the PC on. */
  holdHasNoStream?: boolean;
  /** The stream window is the small floating watching window. */
  miniStream?: boolean;
  /** The problem came while the PC was on, and nothing says that it went off. */
  mayStillBeOn?: boolean;
  /** Idle after a shutdown that was waited for, so the PC is certainly off. */
  shutDown?: boolean;
  /** Why the last stream ended or never opened, in one word from the stream window. */
  streamFailure?: string | null;
  updatedAt: string;
}

export interface StreamStatus {
  incomingFps: number | null;
  decodingFps: number | null;
  latencyMs: number | null;
  latencyVarianceMs: number | null;
  bitrateKbps: number | null;
  audioChannels: number | null;
  videoWidth: number | null;
  videoHeight: number | null;
  videoFps: number | null;
  firstVideoPacket: boolean;
  connectionStatus: number | null;
  pingMs?: number | null;
  networkKbps?: number | null;
  networkDropPercent?: number | null;
  jitterDropPercent?: number | null;
  decodeTimeMs?: number | null;
}

/** Auto quality as the host reports it during a stream. */
export interface StreamQualityState {
  /** The connection stayed weak for 20 seconds; the user has not answered. */
  offer: boolean;
  /** This stream runs at a lowered bitrate until the next connect. */
  lowered: boolean;
  /** The lowered bitrate, or null when not lowered. */
  bitrateKbps: number | null;
  /** The bitrate from the user's settings, used from the next connect on. */
  ceilingKbps: number;
  /** Recording is on, so the offer has no lowering button. */
  recording: boolean;
}

export type StreamPreset =
  | "Custom"
  | "LowLatency"
  | "Balanced"
  | "Quality"
  | "FourKHdr"
  | "Competitive";
export type StreamResolution = "P360" | "P720" | "P1080" | "P1440" | "P2160" | "Custom";
export type StreamAspect = "R16x9" | "R16x10" | "R21x9";
export type StreamCodec = "Auto" | "H264" | "Hevc" | "Av1";
export type StreamDecoder = "Auto" | "Software" | "Hardware";
export type StreamAudio = "Stereo" | "Surround51" | "Surround71";
export type DisplayMode = "Fullscreen" | "Borderless" | "Windowed";
export type CaptureSystemKeys = "Never" | "Fullscreen" | "Always";

export interface StreamSettings {
  preset: StreamPreset;
  resolution: StreamResolution;
  aspectRatio: StreamAspect;
  customWidth: number;
  customHeight: number;
  fps: number;
  bitrateKbps: number;
  codec: StreamCodec;
  decoder: StreamDecoder;
  hdr: boolean;
  yuv444: boolean;
  audio: StreamAudio;
  audioOnHost: boolean;
  displayMode: DisplayMode;
  vsync: boolean;
  framePacing: boolean;
  packetSize: number;
  minimumLatencyMs: number;
  captureSystemKeys: CaptureSystemKeys;
  keepAwake: boolean;
  quitAfter: boolean;
  muteOnFocusLoss: boolean;
  backgroundGamepad: boolean;
  multiController: boolean;
  absoluteMouse: boolean;
  mouseButtonsSwap: boolean;
  touchscreenTrackpad: boolean;
  gameOptimizations: boolean;
  reverseScrollDirection: boolean;
  swapGamepadButtons: boolean;
  /** Mac only: the left Command key works as Ctrl for shortcuts on the cloud PC. */
  commandShortcuts: boolean;
  nightMode: boolean;
  showPerformanceOverlay: boolean;
  autoPair: boolean;
  autoFallback: boolean;
  recommendProfile: boolean;
  /** Lower the picture by itself for a while when the connection stays weak. Off: only asks. */
  autoQuality: boolean;
  openAtLogin: boolean;
  preflight: boolean;
  resumePreset: boolean;
  confirmStop: boolean;
  reduceMotion: boolean;
  recordFps: number;
  recordBitrateKbps: number;
  recordHardware: boolean;
  recordSystemAudio: boolean;
  recordMic: boolean;
  screenshotFormat: "PNG" | "JPEG";
  /** Save the last 30, 60 or 120 seconds from memory with a shortcut in the stream. */
  instantReplay: boolean;
  instantReplaySeconds: number;
  /** What Ctrl+F9 does to the VM. */
  leaveAction: "Ask" | "Keep" | "Stop";
  /** Two-way text clipboard sync with the VM. */
  clipboardSync: boolean;
  /** Send this PC's microphone to the cloud PC while the stream is open. */
  micOn: boolean;
  /** Let files put in Downloads\To Mac on the PC come to this Mac. */
  filesFromPc: boolean;
  /** Use the PC's graphics card and its AI programs on this Mac over the private link. */
  gpuShare: boolean;
}

export interface ClipboardCommand {
  hotkey: string; // "Ctrl+F6"
  text?: string;
}

export type RecordingPhase = "Idle" | "Recording" | "Paused" | "Finalizing" | "Error";

export interface RecordingStatus {
  state: RecordingPhase;
  filePath?: string | null;
  elapsedMs: number;
  width: number;
  height: number;
  fps: number;
  bitrateKbps: number;
  hardware: boolean;
  audio: string;
  warning?: string | null;
  error?: string | null;
  processCpuPercent: number;
  workingSetBytes: number;
  diskFreeBytes: number;
  /** Size of the video so far; missing or 0 when unknown. */
  fileBytes?: number;
}

export interface RecordingRequest {
  fps?: number;
  bitrateKbps?: number;
  hardware?: boolean;
  includeMic?: boolean;
  includeSystemAudio?: boolean;
  screenshotFormat?: "PNG" | "JPEG";
}

export type ScheduleMode = "once" | "weekly";

/** What the owner picks in Settings > Ready at a time. */
export interface ScheduleConfig {
  enabled: boolean;
  mode: ScheduleMode;
  /** Local wall-clock time, HH:mm. */
  time: string;
  /** Local date YYYY-MM-DD when mode is "once". */
  date: string | null;
  /** 0 = Sunday through 6 = Saturday when mode is "weekly". */
  days: number[];
  leadMinutes: number;
  unusedMinutes: number;
}

/** The saved schedule plus the next start the engine worked out. */
export interface ScheduleState extends ScheduleConfig {
  /** ISO-8601 with local offset, null when off, ended or no day is picked. */
  nextStartAt: string | null;
  nextReadyAt: string | null;
  /** The PC that is on now was started by the timer and nobody has used it yet. */
  startedByTimer: boolean;
}

export interface SessionController {
  snapshot: SessionSnapshot;
  plan: PlanSnapshot | null;
  subscribe(listener: () => void): () => void;
  loginWithRefresh(): Promise<PlanSnapshot>;
  login(email: string, password: string): Promise<PlanSnapshot>;
  sendOtp(phone: string): Promise<void>;
  forgotPassword(email: string): Promise<void>;
  loginWithOtp(phone: string, otp: string): Promise<PlanSnapshot>;
  logout(): Promise<void>;
  start(options: { settings: StreamSettings; keepAlive: boolean }): Promise<void>;
  connect(settings: StreamSettings): Promise<void>;
  enableKeepAlive(settings: StreamSettings): Promise<void>;
  setKeepAlive(enabled: boolean): void;
  /** Ctrl+F9: hide the stream while keeping the PC on. False outside Streaming. */
  hideStream(): Promise<boolean>;
  /** Make the stream window small to watch, or bring it back. */
  setMiniStream(on: boolean): Promise<void>;
  /** Save an instant replay from the stream window. */
  saveReplay(): Promise<void>;
  /** Re-read the host diagnostics; they are only pushed on request. */
  refreshDiagnostics?(): Promise<void>;
  /** Answer the host's leave prompt: keep the PC on or stop it. */
  resolveLeave(keep: boolean): Promise<boolean>;
  disconnect(): Promise<void>;
  stop(): Promise<void>;
  startRecording(request?: RecordingRequest): Promise<void>;
  pauseRecording(): Promise<void>;
  resumeRecording(): Promise<void>;
  stopRecording(): Promise<void>;
  takeScreenshot(format?: "PNG" | "JPEG"): Promise<string | null>;
  createClipboardPasteCommand(text?: string): ClipboardCommand;
  /** True only after the host confirmed the save; false after a rollback. */
  setSettings(patch: Partial<StreamSettings>): Promise<boolean>;
  setSchedule(config: ScheduleConfig): Promise<ScheduleState>;
  skipNextStart(readyAt: string, undo?: boolean): Promise<ScheduleState>;
}

/* ————————————————————————————————— Antcloud runtime ————————————————————————————— */

export type ErrorReason =
  | "planRequired"
  | "planExpired"
  | "planover"
  | "daytime"
  | "dual"
  | "serversfull"
  | "vmissue"
  | "vmnotfound"
  | "videonotstarting"
  | "wrongToken"
  | "accountDisabled"
  | "maintenanceFull"
  | "maintenancePartial"
  | "clientMissing"
  | "vpnMissing"
  | "compatibility"
  | "offline"
  | "serverProblem"
  | "settingsNotSaved"
  | "notRunning"
  | "unknown";

export type EndReason = "you" | "idle" | "kept" | "plan" | "error" | "reset" | "lost";

/** Settings captured when a session started, shown beside its data usage. */
export interface SessionSettingsSnapshot {
  resolution: string;
  fps: number;
  bitrateKbps: number;
  codec: string;
  packetSize: number;
  yuv444: boolean;
  hdr: boolean;
}

export interface SessionRecord {
  id: string;
  start: Date;
  minutes: number;
  /** Minutes the PC was held on by keep-alive after you disconnected. */
  held: number;
  heldSpans?: Array<{ start: string; end: string }>;
  ended: EndReason;
  kind: "stream" | "keep";
  /** Bytes the stream pulled down (metered on the stream interface). */
  bytesDown?: number;
  /** Bytes the stream pushed up. */
  bytesUp?: number;
  /** Average ping across the session; missing when none was measured. */
  avgPingMs?: number | null;
  /** Settings in force for this session. */
  settings?: SessionSettingsSnapshot | null;
  /** Mapped error code when the session ended badly. */
  error?: string | null;
}

export type Scenario = "mid" | "low" | "fresh" | "brief";

export interface DevFlags {
  fastClock: boolean;
  nightPlan: boolean;
  maintenance: "none" | "full" | "partial";
  updateAvailable: boolean;
  queueNextBoot: boolean;
  /** Demo only: pretend the last stream ended for this reason. */
  streamFailure?: string;
  /** Makes a start look as if it has hung. */
  slowStart?: boolean;
}

export type Projection =
  | { kind: "none" }
  | { kind: "lasts"; leftAtReset: number; pace: number }
  | { kind: "short"; zeroAt: Date; pace: number }
  | { kind: "burning"; zeroAt: Date; minutesToZero: number; beforeReset: boolean };

export interface Segment {
  id: string;
  /** Position on the plan scale, in minutes: the consumed region runs from `remaining` to the total. */
  from: number;
  to: number;
  held: number;
  kind: "live" | "session" | "earlier";
  session?: SessionRecord;
}

export interface MachineInfo {
  name: string;
  region: string;
  rttMs: number;
  ip: string;
  spec: string;
}

export interface ClientInfo {
  version: string;
  latestVersion: string;
  path: string;
  hash: string;
  updating: boolean;
  updateProgress: number | null;
}

export interface HostCaps {
  h264: boolean;
  hevc: boolean;
  av1: boolean;
  hdr: boolean;
  yuv444: boolean;
  maxFps: number;
  maxWidth: number;
}

export const BOOT_STEPS = [
  { doing: "Getting a PC for you", done: "PC found" },
  { doing: "Connecting your disk", done: "Disk connected" },
  { doing: "Starting Windows", done: "Windows started" },
  { doing: "Getting the stream ready", done: "Stream ready" },
] as const;

export const CONNECT_STAGES = [
  { doing: "Finding your PC", done: "PC found" },
  { doing: "Saying hello", done: "PC answered" },
  { doing: "Pairing", done: "Paired" },
  { doing: "Opening the stream", done: "Stream open" },
] as const;

export const NIGHT_WINDOW = { open: "00:30", close: "09:35" } as const;

export const RESERVE_RATIO = 0.1;
export const READY_WINDOW_S = 38;
export const CLIPBOARD_HOTKEY = "Ctrl+F6";
export const MIC_HOTKEY = "Ctrl+F2";
export const MOUSE_MODE_HOTKEY = "Ctrl+Alt+Shift+L";
export const LOWER_QUALITY_HOTKEY = "Ctrl+Alt+Shift+T";

/** Shortcuts of the stream window, plus the launcher's own that matter while one is open. */
export const HOTKEYS: readonly { keys: string; label: string; macLabel?: string; windowsOnly?: true; macOnly?: true }[] = [
  { keys: "Ctrl+F9", label: "Leave the stream" },
  { keys: CLIPBOARD_HOTKEY, label: "Paste what you copied on this PC" },
  { keys: MIC_HOTKEY, label: "Microphone on or off" },
  { keys: "Ctrl+F5", label: "Show or hide the numbers" },
  { keys: MOUSE_MODE_HOTKEY, label: "Lock the mouse for a game, or free it" },
  { keys: LOWER_QUALITY_HOTKEY, label: "Lower the picture quality when the connection is weak" },
  { keys: "Ctrl+F8", label: "Release or capture the mouse" },
  { keys: "Ctrl+F3", label: "Choose which PC gets keys like Alt+Tab", macLabel: "Choose where keys like ⌘Tab go" },
  { keys: "Ctrl+F10", label: "Full screen on or off" },
  { keys: "Ctrl+Alt+Shift+P", label: "Small stream on or off", macOnly: true },
  { keys: "Ctrl+F7", label: "Minimize the stream" },
  { keys: "Ctrl+F4", label: "Close the connection warning" },
  { keys: "Ctrl+Alt+Shift+R", label: "Save an instant replay" },
  { keys: "Ctrl+Alt+N", label: "Bring this window in front of the stream" },
  { keys: "Ctrl+Shift+X", label: "Stop your PC. Press it twice, in this window only", macLabel: "Stop your PC, in this window only. It asks first" },
  { keys: "Ctrl+Alt+Shift+Q", label: "Close the stream window", windowsOnly: true },
];
