import type {
  ClientInfo,
  HostCaps,
  MachineInfo,
  PlanSnapshot,
  SessionRecord,
  StreamSettings,
  StreamStatus,
  SessionSnapshot,
} from "@/lib/nova/types";
import type { LogLine, NovaEvent } from "@/lib/nova/assemble";

/* ————————————————————————————————————————————————————————————————————————————
   Antcloud host transport contract (WebView2).

   The Windows host injects `window.nova` implementing exactly this shape:

     interface NovaBridge {
       invoke<T>(method: string, payload?: unknown): Promise<T>;
       on(event: string, handler: (payload: unknown) => void): () => void;
     }

   The UI never touches `window.chrome.webview` directly — everything goes
   through this interface, which is what makes the mock host bridge (and the
   test harness) a drop-in for the real host.
   ———————————————————————————————————————————————————————————————————————————— */

export interface NovaBridge {
  invoke<T = unknown>(method: string, payload?: unknown): Promise<T>;
  /** Subscribe to a host event. Returns the unsubscribe function. */
  on(event: string, handler: (payload: unknown) => void): () => void;
}

export function isNovaBridge(x: unknown): x is NovaBridge {
  const b = x as Partial<NovaBridge> | null | undefined;
  return (
    !!b &&
    typeof b === "object" &&
    typeof b.invoke === "function" &&
    typeof b.on === "function"
  );
}

/* ————————————————————————————— methods ——————————————————————————————— */

export const BridgeMethods = {
  sessionLoginWithRefresh: "session.loginWithRefresh",
  sessionLogin: "session.login",
  sessionSendOtp: "session.sendOtp",
  sessionForgotPassword: "session.forgotPassword",
  sessionLoginWithOtp: "session.loginWithOtp",
  sessionLogout: "session.logout",
  sessionStart: "session.start",
  sessionConnect: "session.connect",
  sessionEnableKeepAlive: "session.enableKeepAlive",
  sessionResolveLeave: "session.resolveLeave",
  sessionDisconnect: "session.disconnect",
  sessionStop: "session.stop",
  sessionDismissError: "session.dismissError",
  sessionImportSaved: "session.importSaved",
  sessionCurrent: "session.current",
  settingsGet: "settings.get",
  settingsSet: "settings.set",
  settingsApplyPreset: "settings.applyPreset",
  keepAliveToggle: "keepAlive.toggle",
  sessionHideStream: "session.hideStream",
  keepAliveSet: "keepAlive.set",
  secondDisplayStart: "secondDisplay.start",
  secondDisplayStop: "secondDisplay.stop",
  secondDisplayStatus: "secondDisplay.status",
  linkStatus: "link.status",
  linkSignIn: "link.signIn",
  gamesList: "games.list",
  gamesArt: "games.art",
  gamesPlay: "games.play",
  gamesCancel: "games.cancel",
  gamesShow: "games.show",
  micStatus: "mic.status",
  micSet: "mic.set",
  micOpenSettings: "mic.openSettings",
  environmentGet: "environment.get",
  environmentRecheck: "environment.recheck",
  speedTestRun: "speedtest.run",
  speedTestStatus: "speedtest.status",
  speedTestCancel: "speedtest.cancel",
  diagnosticsGet: "diagnostics.get",
  diagnosticsExport: "diagnostics.export",
  historyList: "history.list",
  logsTail: "logs.tail",
  clipboardPaste: "clipboard.paste",
  shellOpenPlans: "shell.openPlans",
  shellOpenSignup: "shell.openSignup",
  shellOpenSupport: "shell.openSupport",
  shellOpenUpdate: "shell.openUpdate",
  updateDownload: "update.download",
  windowMinimize: "window.minimize",
  windowMaximize: "window.maximize",
  windowClose: "window.close",
  recordingStart: "recording.start",
  recordingPause: "recording.pause",
  recordingResume: "recording.resume",
  recordingStop: "recording.stop",
  recordingScreenshot: "recording.screenshot",
  recordingStatus: "recording.status",
  recordingShowInFolder: "recording.showInFolder",
  updateCheck: "update.check",
} as const;

/* —————————————————————————————— events ——————————————————————————————— */

export const BridgeEvents = {
  snapshotChanged: "session.snapshotChanged",
  planChanged: "session.planChanged",
  streamStatusChanged: "session.streamStatusChanged",
  timeLeftWarning: "session.timeLeftWarning",
  sessionEvent: "session.event",
  environmentChanged: "environment.changed",
  historyChanged: "history.changed",
  logsAppended: "logs.appended",
  settingsChanged: "settings.changed",
  recordingChanged: "recording.changed",
  speedTestProgress: "speedTest.progress",
  speedTestChanged: "speedTest.changed",
  updateChanged: "update.changed",
  secondDisplayChanged: "secondDisplay.changed",
  micChanged: "mic.changed",
  gamesChanged: "games.changed",
} as const;

/** `{ type: NovaEvent }` payloads ride `session.event`; warnings also ride
 *  their dedicated `session.timeLeftWarning` channel. */
export interface SessionEventPayload {
  type: NovaEvent["type"];
  minutes?: number;
  [k: string]: unknown;
}

/* ——————————————————————— environment snapshot ————————————————————————— */

/** What the host reports about the machine it runs on. Every field optional:
 *  missing = unknown, and the UI must say "Unknown" rather than guess. */
export interface EnvironmentSnapshot {
  machine?: Partial<MachineInfo> | null;
  caps?: Partial<HostCaps> | null;
  client?: Partial<Pick<ClientInfo, "version" | "path" | "hash">> | null;
  launcherVersion?: string | null;
  /** Update availability as reported by the host (update.check / events). */
  latestVersion?: string | null;
  updateProgress?: number | null;
  updating?: boolean;
  /** Region maintenance state, when the host tracks it. */
  maintenance?: "none" | "partial" | "full" | null;
  maintenanceMessage?: string | null;
  maintenanceStartTime?: string | null;
  maintenanceShowOnApp?: boolean | null;
  windowsTest?: boolean | null;
  serverTime?: string | null;
}

export interface UpdateCheckResult {
  available: boolean;
  latestVersion?: string | null;
  downloadUrl?: string | null;
  /** Set when the check itself failed; `available: false` is then unknown, not "up to date". */
  error?: string | null;
  /** 0–100 while downloading, null when idle. */
  progress?: number | null;
}

export interface UpdateDownloadResult {
  ok: boolean;
  path?: string | null;
  error?: string | null;
}

export interface DiagnosticsExportResult {
  ok: boolean;
  path?: string | null;
  error?: string | null;
}

export interface ClipboardPasteResult {
  ok: boolean;
  /** Host-returned detail, e.g. "staged — press Ctrl+Alt+Shift+V in the VM". */
  message?: string;
}

/** A game or desktop shortcut found on the cloud PC. */
export interface Game {
  id: string;
  name: string;
  source: "steam" | "epic" | "shortcut";
  /** Changes when the picture changes; null means there is no picture. */
  art?: string | null;
  shape?: "tall" | "wide" | "icon" | null;
  /** Seconds since 1970, 0 when never. */
  lastPlayed?: number;
  /** Shown on Home. */
  shown: boolean;
}

export interface GamesStatus {
  /** "old" means the helper on the cloud PC is too old to list games. */
  helper: "unknown" | "ready" | "old";
  /** Last played first. */
  games: Game[];
  /** Opens by itself once the stream is running. */
  pending?: { id: string; name: string } | null;
}

export interface LinkStatus {
  available: boolean;
  state: "connected" | "waiting" | "starting" | "sign-in" | "error" | "off";
  canSignIn: boolean;
  clipboardAccess?: "ok" | "ask" | "denied";
}

export interface MicStatus {
  on: boolean;
  /** "waiting" means on, but there is no stream to send to. */
  state: "off" | "waiting" | "live" | "error";
  error?: "noMic" | "blocked" | "busy" | "failed" | null;
  device?: string | null;
  /** Your voice is being sent right now. */
  hearing?: boolean;
}

export interface ScreenshotResult {
  ok: boolean;
  path?: string | null;
  error?: string | null;
}

/* ————————————————————————— speed test ————————————————————————————— */

export interface SpeedTestSuggestion {
  bitrateKbps: number;
  resolution: string;
  fps: number;
  /** Upload is under ~2 Mbps: input will feel heavy. Video is unaffected. */
  thinUpload?: boolean;
  /** Measured download minus the suggested bitrate, in kbps. */
  downloadHeadroomKbps?: number;
}

export interface SpeedTestResult {
  startedAt?: string | null;
  completedAt?: string | null;
  latencyMs?: number | null;
  latencyMinMs?: number | null;
  latencyMaxMs?: number | null;
  jitterMs?: number | null;
  lossPercent?: number | null;
  downloadMbps?: number | null;
  uploadMbps?: number | null;
  samples?: number[] | null;
  suggested?: SpeedTestSuggestion | null;
  /** excellent | good | unstable | jittery | slow | weak-upload | unreachable */
  verdict?: string | null;
  /** Why the upload leg failed, when it did. Latency and download still stand. */
  uploadError?: string | null;
  /** Why the download leg failed, when it did. Latency still stands. */
  downloadError?: string | null;
  error?: string | null;
}

export interface SpeedTestProgress {
  stage: string;
  fraction: number;
  detail?: string | null;
}

/* ————————————————————————— host payload types ————————————————————————— */

/** SessionRecord travels with an ISO start date; converted to Date on arrival. */
export interface SessionRecordWire extends Omit<SessionRecord, "start"> {
  start: string;
}

export interface HostSnapshotWire extends Omit<SessionSnapshot, "updatedAt"> {
  updatedAt?: string;
}

export interface PlanWire extends Omit<PlanSnapshot, "renewDate"> {
  renewDate?: string | null;
}

export type HostPlanWire = PlanWire;

export interface SessionCurrentWire {
  snapshot: HostSnapshotWire;
  plan: HostPlanWire | null;
}

export type StreamSettingsWire = StreamSettings;

export type StreamStatusWire = StreamStatus;

export interface DiagnosticsReport {
  generatedAt?: string;
  lines?: Array<{ t?: string; level?: LogLine["level"]; msg: string }>;
  text?: string;
}

export interface LogLineWire {
  t?: string;
  level?: LogLine["level"];
  msg: string;
}
