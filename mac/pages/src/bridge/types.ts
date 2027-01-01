import type {
  ClientInfo,
  HostCaps,
  MachineInfo,
  PlanSnapshot,
  SessionRecord,
  StreamResolution,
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
  scheduleGet: "schedule.get",
  scheduleSet: "schedule.set",
  scheduleSkip: "schedule.skip",
  keepAliveToggle: "keepAlive.toggle",
  sessionHideStream: "session.hideStream",
  sessionLowerQuality: "session.lowerQuality",
  keepAliveSet: "keepAlive.set",
  secondDisplayStart: "secondDisplay.start",
  secondDisplayStop: "secondDisplay.stop",
  secondDisplayStatus: "secondDisplay.status",
  secondDisplayPair: "secondDisplay.pair",
  linkStatus: "link.status",
  linkSignIn: "link.signIn",
  linkSignOut: "link.signOut",
  gamesList: "games.list",
  gamesArt: "games.art",
  gamesPlay: "games.play",
  gamesCancel: "games.cancel",
  gamesShow: "games.show",
  gamesSetSettings: "games.setSettings",
  filesList: "files.list",
  filesSend: "files.send",
  filesCancel: "files.cancel",
  fromPcList: "fromPc.list",
  fromPcCancel: "fromPc.cancel",
  fromPcRetry: "fromPc.retry",
  fromPcShow: "fromPc.show",
  gpuStatus: "gpu.status",
  gpuOpen: "gpu.open",
  downloadsGet: "downloads.get",
  downloadsSet: "downloads.set",
  downloadsCancel: "downloads.cancel",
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
  sessionMiniStream: "session.miniStream",
  sessionSaveReplay: "session.saveReplay",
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
  vegaGet: "vega.get",
  vegaAsk: "vega.ask",
  vegaSet: "vega.set",
  vegaAddService: "vega.addService",
  vegaRemoveService: "vega.removeService",
  vegaSetKey: "vega.setKey",
  vegaRemoveKey: "vega.removeKey",
  vegaTest: "vega.test",
  vegaModels: "vega.models",
  vegaShow: "vega.show",
  vegaForget: "vega.forget",
} as const;

/* —————————————————————————————— events ——————————————————————————————— */

export const BridgeEvents = {
  snapshotChanged: "session.snapshotChanged",
  planChanged: "session.planChanged",
  streamStatusChanged: "session.streamStatusChanged",
  qualityChanged: "session.qualityChanged",
  timeLeftWarning: "session.timeLeftWarning",
  sessionEvent: "session.event",
  environmentChanged: "environment.changed",
  historyChanged: "history.changed",
  logsAppended: "logs.appended",
  settingsChanged: "settings.changed",
  scheduleChanged: "schedule.changed",
  recordingChanged: "recording.changed",
  speedTestProgress: "speedTest.progress",
  speedTestChanged: "speedTest.changed",
  updateChanged: "update.changed",
  secondDisplayChanged: "secondDisplay.changed",
  micChanged: "mic.changed",
  gamesChanged: "games.changed",
  filesChanged: "files.changed",
  fromPcChanged: "fromPc.changed",
  gpuChanged: "gpu.changed",
  downloadsChanged: "downloads.changed",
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

/** Choices that belong to one game. Null means "same as always". */
export interface GameSettings {
  resolution: Exclude<StreamResolution, "Custom"> | null;
  fps: number | null;
  bitrateKbps: number | null;
  mouse: "locked" | "free" | null;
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
  settings: GameSettings;
}

export interface GamesStatus {
  /** "old" means the helper on the cloud PC is too old to list games. */
  helper: "unknown" | "ready" | "old";
  /** Last played first. */
  games: Game[];
  /** Opens by itself once the stream is running. */
  pending?: { id: string; name: string } | null;
  /** The game the running stream is playing through this list. */
  active?: { id: string; name: string } | null;
}

export type FileSendState = "queued" | "sending" | "done" | "cancelled" | "failed";
export type FileSendError =
  | "folder"
  | "notFound"
  | "unreadable"
  | "notConnected"
  | "pcOff"
  | "helperOld"
  | "noRoom"
  | "connection"
  | "unconfirmed"
  | "changed"
  | "changedSaved"
  | "badName"
  | "failed"
  | "cancelled"
  | null;

/** One file being sent to Downloads\From Mac. */
export interface FileSendItem {
  id: string;
  name: string;
  totalBytes: number;
  sentBytes: number;
  state: FileSendState;
  /** The name it got on the PC, when different. */
  savedName?: string | null;
  error?: FileSendError;
}

export interface FilesStatus {
  /** "old" means the helper on the cloud PC is too old to take files. */
  helper: "unknown" | "ready" | "old";
  items: FileSendItem[];
}

export type FileReceiveState = "queued" | "receiving" | "done" | "cancelled" | "failed";
export type FileReceiveError =
  | "connection"
  | "noRoom"
  | "changed"
  | "gone"
  | "unwritable"
  | null;

/** One file coming from Downloads\To Mac on the PC to Downloads > From PC. */
export interface FileReceiveItem {
  id: string;
  name: string;
  totalBytes: number;
  receivedBytes: number;
  state: FileReceiveState;
  /** The name it got in Downloads > From PC, when different. */
  savedName: string | null;
  error: FileReceiveError;
}

export interface FromPcStatus {
  /** "old" means the helper on the cloud PC is too old to send files. */
  helper: "unknown" | "ok" | "old";
  folder: string;
  /** Files and folders in the folder that cannot be sent. */
  skipped: number;
  items: FileReceiveItem[];
}

export type GpuState = "off" | "pcOff" | "linkOff" | "oldHelper" | "ready";

/** One graphics card of the cloud PC. */
export interface GpuInfo {
  name: string;
  memoryMB: number;
  /** Null when the PC does not say. */
  usedMB?: number | null;
  busyPercent?: number | null;
}

/** One AI program on the cloud PC that the private link can carry. */
export interface GpuProgram {
  id: string;
  name: string;
  running: boolean;
  /** Has a page of its own to open in the browser. */
  web: boolean;
  /** Model names for Ollama and LM Studio, otherwise empty. */
  models: string[];
  /** The address on this Mac, or null when the link could not carry it. */
  address: string | null;
  error: "portTaken" | null;
}

/** What the host reports about sharing the PC's graphics card with this Mac. */
export interface GpuStatus {
  on: boolean;
  state: GpuState;
  /** Something is moving through the shared connections now. */
  busy: boolean;
  gpus: GpuInfo[];
  programs: GpuProgram[];
}

export type DownloadsPhase = "off" | "watching" | "waiting" | "ask" | "turningOff" | "blocked";
export type DownloadSourceState = "downloading" | "none" | "unknown";
export type DownloadsReason =
  | "helperOld"
  | "linkOff"
  | "unknown"
  | "notifyFailed"
  | "slept"
  | "stopFailed"
  | "upload"
  | "sessionEnded"
  | "turnedOff"
  | null;

/** Turn off when downloads finish, for this session. */
export interface DownloadsStatus {
  armed: boolean;
  phase: DownloadsPhase;
  helper: "unknown" | "ready" | "old";
  steam: DownloadSourceState;
  epic: DownloadSourceState;
  quietLeftSec: number | null;
  /** When the 2-minute warning ends, ISO date. */
  turnOffAt: string | null;
  reason?: DownloadsReason;
}

export interface LinkStatus {
  available: boolean;
  state: "connected" | "waiting" | "starting" | "sign-in" | "error" | "off";
  canSignIn: boolean;
  /** The Tailscale account of this side, once it is signed in. */
  account?: string | null;
  /** Why the link is in the error state, as reported by the host. Never shown as it is. */
  detail?: string | null;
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

/* ——————————————————————————————- Vega ———————————————————————————————— */

/** How a service wants to be asked. */
export type VegaFormat = "openai" | "anthropic";

/** What a sentence from the app's window should become: do it on the PC, or only answer. */
export type VegaAsk = "pc" | "ask";

/** What a model can take in or give out. */
export type VegaSense = "text" | "image" | "audio" | "video" | "file";

/** The jobs a model can do for Vega. */
export type VegaJob = "brain" | "hearing" | "speaking" | "live";

/** A model's main use. */
export type VegaModelKind = "chat" | "live" | "hears" | "speaks" | "other";

/** A place that offers models: a base address, a style and a key in the Keychain. */
export interface VegaService {
  id: string;
  name: string;
  format: VegaFormat;
  address: string;
}

/** One service and one model of it. Empty strings mean nothing is picked. */
export interface VegaModelPick {
  service: string;
  model: string;
}

export interface VegaHearingChoice {
  how: "mac" | "service";
  pick: VegaModelPick;
}

export interface VegaSpeakingChoice {
  how: "off" | "mac" | "service";
  pick: VegaModelPick;
  /** The service's voice name, for example "alloy". */
  speaker: string;
}

export interface VegaLiveChoice {
  on: boolean;
  pick: VegaModelPick;
  /** Empty: the usual voice. */
  speaker: string;
}

/** Who works on the PC when the owner talks to Vega. */
export type VegaAgent = "live" | "both";

/** How the owner agrees to a risky step. */
export type VegaConfirm = "click" | "voice";

/** Everything about Vega the person can set. Keys are never in here. */
export interface VegaSettings {
  enabled: boolean;
  services: VegaService[];
  brain: VegaModelPick;
  hearing: VegaHearingChoice;
  speaking: VegaSpeakingChoice;
  live: VegaLiveChoice;
  search: boolean;
  everyStep: boolean;
  remembers: boolean;
  /** Sees changes on the PC by herself during a talk. An older app sends none: that counts as on. */
  watchesLive?: boolean;
  /** "live": Google's live voice does it all. "both": long, hard jobs go to the assistant. */
  agent: VegaAgent;
  /** "click": a click on Go ahead in the bar. "voice": during live talk the owner's spoken yes is enough. */
  confirm: VegaConfirm;
}

/** Only the top-level parts of the settings that changed. Services change on their own. */
export type VegaSettingsPatch = Partial<Omit<VegaSettings, "services">>;

export type VegaLiveKind = "gemini" | "openai";

/** One model a service offers, with what it can do. */
export interface VegaModel {
  id: string;
  name: string;
  kind: VegaModelKind;
  takes: VegaSense[];
  gives: VegaSense[];
  /** False: the service did not say, so kind, takes and gives are a guess from the name. */
  known: boolean;
  /** How much it can read at once, in tokens. */
  context?: number;
  /** The jobs it can do. */
  fits: VegaJob[];
  /** The jobs this app suggests it for. */
  suggested: VegaJob[];
}

/** What the page needs to draw the Vega settings. Never holds a key. */
export interface VegaState {
  settings: VegaSettings;
  /** Whether a key is saved for each service, and for "search". */
  keys: Record<string, boolean>;
  /** Whether a key is needed. False for a model on this Mac. */
  needsKey: Record<string, boolean>;
  /** Only the services that offer spoken conversation, and which one they have. */
  live: Record<string, VegaLiveKind>;
  shortcut: string;
  /** On, with a main model picked, its service there, and its key if it needs one. */
  ready: boolean;
}

export interface VegaTestResult {
  ok: boolean;
  message: string;
}

export interface VegaModelsResult {
  models: VegaModel[];
}

export interface VegaAddServiceInput {
  name: string;
  format: VegaFormat;
  address: string;
  key: string;
}

export interface VegaAddServiceResult extends VegaState {
  added: string;
}
