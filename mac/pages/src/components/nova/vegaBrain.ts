import { daysUntil, fmtDate, fmtDur, fmtMbps, resetText, resolutionLabel } from "@/lib/nova/format";
import { shortcut } from "@/lib/nova/platform";
import { streamFailureText } from "@/lib/nova/streamFailure";
import { CLIPBOARD_HOTKEY, MIC_HOTKEY, MOUSE_MODE_HOTKEY, type StreamResolution, type StreamSettings } from "@/lib/nova/types";
import type { NovaState } from "@/lib/nova/mockController";
import type { VegaMood } from "./VegaFigure";

/* What Vega knows. Plain rules over the app's own numbers for the app itself;
   jobs on the cloud PC and questions the rules cannot answer go to the AI
   helper when it is on and ready. She only offers what the app can really do. */

export type VegaAct =
  | { do: "start" | "stop" | "connect" | "leave" | "plans" | "shortcuts" }
  | { do: "mic"; on: boolean }
  | { do: "page"; to: string }
  | { do: "set"; patch: Partial<StreamSettings>; saved: string }
  | { do: "ask"; question: string };

/** Whether the AI helper is switched on and has its service, key and main model. */
export interface VegaHelper {
  on: boolean;
  ready: boolean;
}

export type VegaUnderstanding =
  | { kind: "reply"; reply: VegaReply; sure: boolean }
  | { kind: "hand"; as: "pc" | "ask" };

const OFF: VegaHelper = { on: false, ready: false };

export interface VegaButton {
  label: string;
  act: VegaAct;
}

export interface VegaReply {
  mood: VegaMood;
  title: string;
  text?: string;
  buttons?: VegaButton[];
  /** Worth a dot on her button. */
  urgent?: boolean;
}

const page = (label: string, to: string): VegaButton => ({ label, act: { do: "page", to } });
const set = (label: string, patch: Partial<StreamSettings>, saved: string): VegaButton => ({
  label,
  // As on the settings page: a ready-made setting that is changed becomes your own.
  act: { do: "set", patch: "resolution" in patch || "fps" in patch || "bitrateKbps" in patch ? { ...patch, preset: "Custom" } : patch, saved },
});
const START: VegaButton = { label: "Start PC", act: { do: "start" } };
const STOP: VegaButton = { label: "Stop PC", act: { do: "stop" } };
const CONNECT: VegaButton = { label: "Connect", act: { do: "connect" } };
const SPEED = page("Test my internet", "/speedtest");
const PICTURE = page("Picture settings", "/stream-settings");

const SETUP: VegaButton = { label: "Set up Vega", act: { do: "page", to: "/settings?section=vega" } };

/** The reply for a job on the PC when the helper has no service or key yet. */
function setupReply(): VegaReply {
  return {
    mood: "shy",
    title: "I can do that on your PC once I have an AI service and its key",
    text: "Set up Vega first: add a service, its key and a main model. Then ask me again.",
    buttons: [SETUP],
  };
}

/** The PC has to be on before a job can run there. */
function pcOffReply(n: NovaState): VegaReply {
  const shutting = n.snapshot.state === "Cooldown";
  return {
    mood: "idle",
    title: "Your PC isn't on",
    text: shutting
      ? "Your PC needs to run first. It is still shutting down, so start it again in about 90 seconds."
      : "Your PC needs to run first. Start it, then ask me again.",
    buttons: [START],
  };
}

/** The PC is on but its picture is not open, so Vega cannot see it. */
function streamNeededReply(): VegaReply {
  return {
    mood: "idle",
    title: "Open the stream first",
    text: "Connect to your PC, then ask me again.",
    buttons: [CONNECT],
  };
}

function unknownReply(withSetup: boolean): VegaReply {
  const buttons = [
    ...(withSetup ? [SETUP] : []),
    { label: "Show the shortcuts", act: { do: "shortcuts" } } as VegaButton,
    page("Help and logs", "/settings?section=help"),
  ];
  return {
    mood: "shy",
    title: "I don't know that one",
    text: "I know about your time, your PC, the picture, sound and shortcuts.",
    buttons,
  };
}

function whoReply(helper: VegaHelper): VegaReply {
  return {
    mood: "cheer",
    title: "I'm Vega",
    text: helper.ready
      ? "I look after your time, your PC and your picture. I answer what the app knows here. Jobs on your PC and questions I can't answer go to the AI service you chose."
      : helper.on
        ? "I look after your time, your PC and your picture. I answer what the app knows here. Once set up, jobs on your PC and questions I can't answer go to the AI service you chose."
        : "I look after your time, your PC and your picture. I work from the app's own numbers, and nothing you ask me leaves this computer.",
  };
}

const HIGH_DELAY_MS = 100;
const LOSS_PERCENT = 2;

const minutesLeft = (n: NovaState) => Math.max(0, Math.ceil(n.remaining - 1e-6));

/** Gigabytes in an hour of streaming, at most. */
export const gbPerHour = (kbps: number) => (kbps * 3600) / 8 / 1e6;
const gb = (kbps: number) => {
  const v = gbPerHour(kbps);
  return v < 10 ? String(Math.round(v * 10) / 10) : String(Math.round(v));
};

/** One step down from the present picture, or null when it is light already. */
export function lighter(s: StreamSettings): VegaButton | null {
  if (s.fps > 60) return set("Use 60 fps", { fps: 60 }, "60 fps");
  if (s.bitrateKbps > 10_000) {
    const kbps = Math.max(8_000, Math.round((s.bitrateKbps * 0.6) / 1000) * 1000);
    return set(`Use ${fmtMbps(kbps)}`, { bitrateKbps: kbps }, fmtMbps(kbps));
  }
  if (["P1080", "P1440", "P2160"].includes(s.resolution)) return set("Use 720p", { resolution: "P720" }, "720p");
  return null;
}

const some = (...buttons: (VegaButton | null | false | undefined)[]) => buttons.filter(Boolean) as VegaButton[];

/** The buttons that make sense for the PC as it is now. */
function pcButtons(n: NovaState): VegaButton[] {
  switch (n.snapshot.state) {
    case "Idle":
      return n.remaining > 0 && n.totalMinutes > 0 ? [START] : [];
    case "Ready":
    case "KeepAlive":
      return [CONNECT, STOP];
    case "Streaming":
      return [STOP];
    case "Starting":
    case "Booting":
      return [{ label: "Cancel start", act: { do: "stop" } }];
    default:
      return [];
  }
}

/** How the plan's time is going. */
function time(n: NovaState): VegaReply {
  if (n.plan && n.totalMinutes <= 0) {
    return {
      mood: "idle",
      title: "You have no plan yet",
      text: "Pick one on the Antcloud website. Your hours show up here.",
      buttons: [{ label: "See the plans", act: { do: "plans" } }],
      urgent: true,
    };
  }
  const left = minutesLeft(n);
  const reset = resetText(n.resetAt, "");
  if (left === 0) {
    return {
      mood: "alert",
      title: "Your plan time is used up",
      text: reset ? `You get new hours on ${reset}.` : undefined,
      buttons: [{ label: "See the plans", act: { do: "plans" } }],
      urgent: true,
    };
  }
  const days = reset && n.resetAt ? Math.max(1, daysUntil(n.resetAt, n.now)) : 0;
  const aDay = days ? left / days : 0;
  if (left <= n.reserveMinutes) {
    return {
      mood: "alert",
      title: `Only ${fmtDur(left)} left`,
      text: reset ? `Your plan resets on ${reset}. Your PC stops by itself when the time runs out.` : "Your PC stops by itself when the time runs out.",
      buttons: [page("Where it went", "/history")],
      urgent: true,
    };
  }
  if (n.projection.kind === "short") {
    return {
      mood: "alert",
      title: `Your time runs out on ${fmtDate(n.projection.zeroAt)}`,
      text: `You play about ${fmtDur(n.projection.pace)} a day. Stay under ${fmtDur(aDay)} and it lasts until the plan resets on ${reset}.`,
      buttons: [page("Where it went", "/history")],
      urgent: true,
    };
  }
  if (!days) return { mood: "happy", title: `You have ${fmtDur(left)} left` };
  if (aDay >= 12 * 60) {
    return {
      mood: "happy",
      title: "You have plenty of time",
      text: `${fmtDur(left)} for the ${days === 1 ? "day" : `${days} days`} until your plan resets on ${reset}.`,
    };
  }
  return {
    mood: "happy",
    title: `You can play ${fmtDur(aDay)} a day`,
    text: `That makes your ${fmtDur(left)} last until the plan resets on ${reset}.`,
  };
}

/** How the open stream is doing, from its own measurements. */
function stream(n: NovaState): VegaReply {
  const s = n.stream;
  const loss = s?.networkDropPercent ?? 0;
  const delay = s?.latencyMs ?? null;
  const less = lighter(n.settings);
  if (loss > LOSS_PERCENT) {
    return {
      mood: "alert",
      title: "Some of the picture gets lost",
      text: `${loss.toFixed(1)}% does not arrive. A lighter picture helps, and so does a cable or sitting nearer to the router.`,
      buttons: some(less, SPEED),
      urgent: true,
    };
  }
  if (delay != null && delay > HIGH_DELAY_MS) {
    return {
      mood: "alert",
      title: `The delay is high: ${Math.round(delay)} ms`,
      text: "Something else may be using your internet. Pause downloads, or move nearer to the router.",
      buttons: some(less),
      urgent: true,
    };
  }
  const facts = [
    s?.decodingFps != null && s.decodingFps > 0 ? `${Math.round(s.decodingFps)} pictures a second` : null,
    delay != null && delay > 0 ? `${Math.round(delay)} ms delay` : null,
  ].filter(Boolean);
  return {
    mood: "happy",
    title: "Your stream runs well",
    text: facts.length ? `${facts.join(", ")}.` : undefined,
  };
}

function pc(n: NovaState): VegaReply | null {
  const { state, queuePosition, mayStillBeOn } = n.snapshot;
  switch (state) {
    case "Streaming":
      return stream(n);
    case "KeepAlive":
      return {
        mood: "working",
        title: "Your PC is still on",
        text:
          n.heldSec >= 60
            ? `It has been kept on for ${fmtDur(n.heldSec / 60)}, and that comes off your plan.`
            : "It uses plan time until you stop it.",
        buttons: [CONNECT, STOP],
        urgent: n.idleSec > 30 * 60,
      };
    case "Ready":
      return { mood: "cheer", title: "Your PC is ready", text: "Connect soon, or it turns itself off.", buttons: [CONNECT, STOP] };
    case "Connecting":
      return { mood: "working", title: "Opening the stream" };
    case "Starting":
    case "Booting":
      return queuePosition
        ? {
            mood: "working",
            title: "Every PC is in use",
            // The host says -1 when it waits for a free PC and does not know the place in line.
            text: `${queuePosition > 0 ? `You are number ${queuePosition} in line. ` : ""}Your start goes on by itself.`,
            buttons: pcButtons(n),
          }
        : { mood: "working", title: "Your PC is starting", text: "That usually takes about a minute.", buttons: pcButtons(n) };
    case "Cooldown":
      return { mood: "working", title: "Your PC is shutting down", text: "It saves your disk first. You can start it again in about 90 seconds." };
    case "Error":
      return mayStillBeOn
        ? { mood: "alert", title: "Your PC may still be on", text: "If it is, it uses plan time.", buttons: [STOP], urgent: true }
        : { mood: "alert", title: "Something went wrong", text: "The page says what you can do about it.", buttons: [page("Open the logs", "/logs")] };
    default:
      return null;
  }
}

/** Why the last stream broke off, if it did. */
function trouble(n: NovaState, mac: boolean): VegaReply | null {
  const why = streamFailureText(n.snapshot.streamFailure, mac);
  if (!why || n.snapshot.state === "Streaming") return null;
  return { mood: "alert", title: "Your last stream broke off", text: why, buttons: some(SPEED, lighter(n.settings)), urgent: true };
}

function data(n: NovaState): VegaReply {
  const { bitrateKbps } = n.settings;
  return {
    mood: "idle",
    title: `Streaming uses up to ${gb(bitrateKbps)} GB an hour`,
    text: `That is ${fmtMbps(bitrateKbps)}. Good to know on mobile data.`,
    buttons: some(lighter(n.settings), page("What I used", "/history")),
  };
}

/** What matters now, most pressing first. Never empty. */
export function insights(n: NovaState, mac: boolean): VegaReply[] {
  const plan = time(n);
  const now = pc(n);
  const broke = trouble(n, mac);
  const all = [now, broke, plan].filter((r): r is VegaReply => !!r);
  if (n.snapshot.state === "Idle") {
    if (!broke && plan.mood === "happy") plan.buttons = [...pcButtons(n), ...(plan.buttons ?? [])];
    all.push(data(n));
  }
  return all.sort((a, b) => Number(!!b.urgent) - Number(!!a.urgent));
}

/* ——— questions ——— */

const RESOLUTION: Record<string, StreamResolution> = {
  "360": "P360", "720": "P720", "1080": "P1080", "1440": "P1440", "2160": "P2160", "2k": "P1440", "4k": "P2160",
};
const FPS = [30, 60, 90, 120, 144, 240];

/** "1440p at 90 fps and 30 mbps" as settings, or null when it names none. */
export function wantedPicture(q: string): { patch: Partial<StreamSettings>; words: string } | null {
  const patch: Partial<StreamSettings> = {};
  const words: string[] = [];
  const size = /\b(?:(360|720|1080|1440|2160)p?|([24]k))\b/.exec(q);
  if (size) {
    patch.resolution = RESOLUTION[size[1] ?? size[2]];
    words.push(resolutionLabel(patch.resolution));
  }
  const fps = Number(/\b(\d{2,3}) ?(?:fps|hz|frames)\b/.exec(q)?.[1]);
  if (FPS.includes(fps)) {
    patch.fps = fps;
    words.push(`${fps} fps`);
  }
  const mbps = Number(/\b(\d{1,3}) ?(?:mbps|mbit|mb|megabits?)\b/.exec(q)?.[1]);
  if (mbps >= 1 && mbps <= 100) {
    patch.bitrateKbps = mbps * 1000;
    words.push(`${mbps} Mbps`);
  }
  return words.length ? { patch, words: words.join(", ") } : null;
}

type Topic = [RegExp, (n: NovaState, mac: boolean, helper: VegaHelper, q: string) => VegaReply];

const keys = (combo: string, mac: boolean) => shortcut(combo, mac);

/** A page of the app the person asked to open. */
function pageReplyFor(q: string, n: NovaState): VegaReply {
  if (/\b(picture|stream|video) ?settings\b/.test(q)) {
    return { mood: "idle", title: "Picture settings", text: "Resolution, frame rate, quality, sound and mouse.", buttons: [PICTURE] };
  }
  if (/\bhistory\b/.test(q)) return { mood: "idle", title: "History is right here", buttons: [page("Open History", "/history")] };
  if (/\bspeed ?test\b/.test(q)) {
    return {
      mood: "idle",
      title: "Let's see what your internet can do",
      text: "The test takes a moment and then tells you which picture fits.",
      buttons: [SPEED],
    };
  }
  if (/\bgames\b/.test(q)) {
    return {
      mood: "happy",
      title: "Your games are right here",
      text: "Install them on your cloud PC like on any Windows PC. Your disk is kept between sessions.",
      buttons: [page("My games", "/games")],
    };
  }
  if (/\blogs?\b/.test(q)) return { mood: "idle", title: "The logs are right here", buttons: [page("Open the logs", "/logs")] };
  if (/\baccount\b/.test(q)) {
    return { mood: "shy", title: "That's under Account", text: "I never see your password.", buttons: [page("Open Account", "/settings?section=account")] };
  }
  if (/\bupdates?\b/.test(q)) {
    return { mood: "idle", title: `This is version ${n.launcherVersion}`, buttons: [page("Open Updates", "/settings?section=updates")] };
  }
  return { mood: "idle", title: "Settings is right here", text: "Open it to change the stream, clipboard and more.", buttons: [page("Open settings", "/settings")] };
}

/** Vega's own settings, opened on the Vega section of Settings. */
function vegaSettingsReply(): VegaReply {
  return {
    mood: "idle",
    title: "Vega settings are right here",
    text: "Turn web search, live conversation and asking before every step on or off there.",
    buttons: [page("Open Vega settings", "/settings?section=vega")],
  };
}

/** First match wins, so the narrow ones come first. */
const TOPICS: Topic[] = [
  [/\b(who|what) are you\b|your name|are you (an? )?(ai|bot|real)/, (_n, _mac, helper) => whoReply(helper)],
  [/^(hi|hey|hello|yo|sup|hii+)\b/, (n, mac) => ({ ...insights(n, mac)[0], mood: "cheer" })],
  [/\b(thanks?|thank you|thx|nice|great|love you|good (job|girl))\b/, () => ({ mood: "cheer", title: "Any time", text: "Have a good session." })],
  [/\b(mic|microphone|voice|hear me|discord)\b/, (n, mac) => ({
    mood: "idle",
    title: n.settings.micOn ? "Your microphone is on" : "Your microphone is off",
    text: `${keys(MIC_HOTKEY, mac)} switches it while you play.`,
    buttons: [{ label: n.settings.micOn ? "Turn it off" : "Turn it on", act: { do: "mic", on: !n.settings.micOn } }],
  })],
  [/\b(no )?(sound|audio|speakers?|mute|volume|headphones?)\b/, (n) => ({
    mood: "idle",
    title: "No sound?",
    text: n.settings.muteOnFocusLoss
      ? "The stream goes quiet while another window is in front. You can switch that off."
      : "Check the volume here, then the one on your cloud PC's taskbar.",
    buttons: some(n.settings.muteOnFocusLoss && set("Keep the sound on", { muteOnFocusLoss: false }, "Sound stays on"), PICTURE),
  })],
  [/\b(mouse|cursor|pointer|aim|camera)\b/, (_n, mac) => ({
    mood: "idle",
    title: `Press ${keys(MOUSE_MODE_HOTKEY, mac)}`,
    text: "It locks the mouse in the stream, as games need, and frees it again for the desktop.",
    buttons: [PICTURE],
  })],
  [/\b(controller|gamepad|joystick|ps[45]|xbox|dualsense)\b/, () => ({
    mood: "idle",
    title: "Connect it, then test it here",
    text: "You can see every button and stick move, and feel it rumble.",
    buttons: [page("Test my controller", "/controller")],
  })],
  [/\b(record|recording|clip|video of|capture)\b/, (_n, mac) => ({
    mood: "idle",
    title: "Start it on the Streaming page",
    text: `Or press ${keys("Ctrl+Shift+R", mac)} in this window while a stream is open. The video is saved on this computer.`,
    buttons: [page("Recording settings", "/settings?section=capture")],
  })],
  [/\bscreen ?shots?\b/, (_n, mac) => ({
    mood: "idle",
    title: "Take it on the Streaming page",
    text: `Or press ${keys("Ctrl+Shift+S", mac)} in this window while a stream is open. It is saved with your recordings.`,
  })],
  [/\b(copy|paste|clipboard)\b/, (n, mac) => ({
    mood: "idle",
    title: n.settings.clipboardSync ? "Copy here, paste there" : "Sharing the clipboard is off",
    text: n.settings.clipboardSync
      ? `Text you copy works on both computers. If it doesn't, ${keys(CLIPBOARD_HOTKEY, mac)} types it into the stream.`
      : `${keys(CLIPBOARD_HOTKEY, mac)} still sends the text you copied last.`,
    buttons: some(!n.settings.clipboardSync && set("Share the clipboard", { clipboardSync: true }, "Clipboard shared"), page("Clipboard settings", "/settings?section=clipboard")),
  })],
  [/\b(shortcuts?|hot ?keys?|keyboard|keys)\b/, (_n, mac) => ({
    mood: "idle",
    title: "They're all on one list",
    text: `${mac ? "⌘/" : "F1"} opens it any time.`,
    buttons: [{ label: "Show the shortcuts", act: { do: "shortcuts" } }],
  })],
  [
    /\b(?:turn|switch)\s+(?:on|off)\s+(?:the\s+)?(?:web search|live conversation)\b|\b(?:enable|disable)\s+(?:the\s+)?(?:web search|live conversation)\b|\bask before (?:every|each) step\b|\bvega settings\b/,
    () => vegaSettingsReply(),
  ],
  [
    /\b(?:open|show|go to|take me to|bring up|where is|where are)\b.*\b(?:settings|history|speed ?test|my games|games page|logs?|account|updates?)\b|\b(?:settings|history|speed ?test|my games|games page|logs?|account|updates?)\b.*\b(?:kholo|khol do|khol|open karo|dikhao)\b/,
    (n, _mac, _helper, q) => pageReplyFor(q, n),
  ],
  [/\b(full ?screen|window(ed)?|black bars?)\b/, (_n, mac) => ({
    mood: "idle",
    title: `Press ${keys("Ctrl+F10", mac)} in the stream`,
    text: "It switches between full screen and a window.",
  })],
  [/\b(lag+(ing|gy|s)?|stutter\w*|slow|freez\w*|choppy|delay|ping|latency|jitter|internet|wi-?fi|connection|drops?|disconnect\w*|speed)\b/, (n, mac) => {
    if (n.snapshot.state === "Streaming") return stream(n);
    return trouble(n, mac) ?? {
      mood: "idle",
      title: "Let's see what your internet can do",
      text: "The test takes a moment and then tells you which picture fits.",
      buttons: some(SPEED, lighter(n.settings)),
    };
  }],
  [/\b(data|gigabytes?|gbs?|hotspot|mobile|tether\w*)\b/, (n) => data(n)],
  [/\b(blurr?y|pixel\w*|quality|resolution|sharp\w*|picture|graphics|bitrate|fps|frames?|hdr)\b/, (n) => {
    const { bitrateKbps: now } = n.settings;
    const more = Math.min(100_000, Math.round((now * 1.5) / 1000) * 1000);
    return {
      mood: "idle",
      title: `You stream at ${resolutionLabel(n.settings.resolution)}, ${n.settings.fps} fps, ${fmtMbps(now)}`,
      text: "More Mbps gives a cleaner picture, if your internet can carry it. Tell me a number and I set it.",
      buttons: some(more > now && set(`Use ${fmtMbps(more)}`, { bitrateKbps: more }, fmtMbps(more)), SPEED, PICTURE),
    };
  }],
  [/\b(keep|stay|leave|hide|minimi[sz]e|exit|quit|away|afk|brb)\b|\bclose (?:the )?(?:stream|connection)\b/, (n, mac) => ({
    mood: "idle",
    title: `Press ${keys("Ctrl+F9", mac)} to leave the stream`,
    text:
      n.settings.leaveAction === "Keep"
        ? "Your PC then stays on, and uses plan time."
        : n.settings.leaveAction === "Stop"
          ? "Your PC then shuts down."
          : "It asks whether your PC should stay on or stop.",
    buttons:
      n.snapshot.state === "Streaming"
        ? [{ label: "Hide the stream", act: { do: "leave" } }, STOP]
        : some(
            n.settings.leaveAction !== "Keep" && set("Always keep it on", { leaveAction: "Keep" }, "Your PC stays on"),
            n.settings.leaveAction !== "Stop" && set("Always stop it", { leaveAction: "Stop" }, "Your PC stops"),
          ),
  })],
  [/\b(stop|shut ?down|(?:restart|reboot)\s+(?:my |the |this |cloud )*(?:pc|computer|laptop|system)|switch off (?:my |the )?(?:pc|computer)|turn (it |my pc |the pc )?off|power off|end)\b|\b(?:pc|computer|laptop|system)\s+(?:ko\s+)?(?:band|bandh)\s+(?:karo|kar|kar do|kijiye|do)\b/, (n) => {
    const buttons = pcButtons(n).filter((b) => b.act.do === "stop");
    return buttons.length
      ? { mood: "idle", title: "Shall I stop your PC?", text: "Save your open work first. Your disk is kept.", buttons }
      : (pc(n) ?? { mood: "happy", title: "Your PC is off", text: "It uses no plan time." });
  }],
  [/\b(games?|steam|epic|install)\b/, () => ({
    mood: "happy",
    title: "Your games stay on your cloud PC",
    text: "Install them there like on any Windows PC. Your disk is kept between sessions.",
    buttons: [page("My games", "/games")],
  })],
  [/\b(time|hours?|minutes?|left|plan|resets?|renew\w*|expire\w*|runs? out|long|much)\b/, (n) => time(n)],
  [/\b(buy|upgrade|price|pay|subscri\w*|money|cost)\b/, () => ({
    mood: "idle",
    title: "Plans are on the Antcloud website",
    buttons: [{ label: "See the plans", act: { do: "plans" } }],
  })],
  [/\b(sign ?out|log ?out|account|password|email)\b/, () => ({
    mood: "shy",
    title: "That's under Account",
    text: "I never see your password.",
    buttons: [page("Open Account", "/settings?section=account")],
  })],
  [/\b(update|version)\b/, (n) => ({
    mood: "idle",
    title: `This is version ${n.launcherVersion}`,
    buttons: [page("Open Updates", "/settings?section=updates")],
  })],
  [
    /\b(start|play|open|launch|boot|connect|resume|go|turn (it |my pc |the pc )?on|status|on)\b|\b(?:pc|computer|laptop|system)\s+(?:ko\s+)?(?:chalu|on|start|kholo)\s+(?:karo|kar|kar do|kijiye|do)\b|\b(?:pc|computer|laptop|system)\s+kholo\b/,
    (n) => pc(n) ?? { ...time(n), ...(n.remaining > 0 ? { title: "Ready when you are", mood: "cheer" as const, buttons: pcButtons(n) } : {}) },
  ],
];

/* ——— what is the app's own, and what is a job on the PC ——— */

const cleanQuestion = (question: string) =>
  question.toLowerCase().replace(/[’']/g, "'").replace(/\s+/g, " ").trim();

function pictureReply(q: string, n: NovaState): VegaReply | null {
  const picture = wantedPicture(q);
  if (!picture) return null;
  const tooFast = n.capsKnown && !!picture.patch.fps && picture.patch.fps > n.caps.maxFps;
  if (tooFast) return { mood: "alert", title: `Your cloud PC goes up to ${n.caps.maxFps} fps`, buttons: [PICTURE] };
  return {
    mood: "happy",
    title: `Switch to ${picture.words}?`,
    text: "It counts from the next time you connect.",
    buttons: [set("Switch", picture.patch, picture.words), PICTURE],
  };
}

function ruleReply(q: string, n: NovaState, mac: boolean, helper: VegaHelper): VegaReply | null {
  const picture = pictureReply(q, n);
  if (picture) return picture;
  for (const [match, reply] of TOPICS) if (match.test(q)) return reply(n, mac, helper, q);
  return null;
}

const HINGLISH_PC =
  /\b(kholo|khol do|khol|open karo|open kar do|band karo|band kar do|band kar|bandh karo|bandh kar do|bandh kar|chalu karo|chalu kar do|chalu kar|on karo|off karo|chalao|chala do|bajao|baja do|install karo|download karo|delete karo|hata do|hatao|badha do|kam kar do|tez karo|dikhao)\b/;

const PC_SYSTEM =
  /\b(?:windows|pc|computer|laptop|pc's|computer's)\s+(?:settings|control panel|taskbar|start menu|registry|file explorer|explorer|update|updates|wallpaper|background|theme|lock screen|desktop|defender|firewall|security|store|features|powershell|command prompt|terminal)\b|\b(?:control panel|task manager|device manager|file explorer|recycle bin|start menu|windows explorer|display settings|sound settings|audio settings|mouse settings|keyboard settings|touchpad settings|network settings|bluetooth settings|wifi settings|wireless settings|windows settings|windows update|windows defender|windows firewall|windows security|registry editor)\b/;

const WEB_SITES =
  /\b(youtube|google|gmail|netflix|spotify|twitch|facebook|instagram|whatsapp|telegram|twitter|reddit|amazon|flipkart|chatgpt|hotstar|prime video|linkedin|github)\b/;

const APP_WORDS =
  /^(?:pc|computer|laptop|system|stream|streaming|connection|remote desktop|settings|preferences|history|speed ?test|internet test|logs?|help|account|updates?|shortcuts?|keyboard shortcuts|clipboard|controller|recordings?|screenshots?|plans?|vega|vega settings|web search|live conversation|ask before every step|antcloud|home|dashboard|login|sign in|profile|picture settings|stream settings|recording settings|clipboard settings|mic(?:rophone)?|sound|audio|speakers?|notifications?|time|mouse|windowed mode)\b/;

const PC_VERBS =
  "open|launch|start|run|play|install|uninstall|download|update|upgrade|close|exit|quit|leave|stop|shut down|turn off|turn on|restart|reboot|delete|remove|watch|pause|resume|skip|go to|go into|navigate to|take me to|" +
  "click|double-click|right-click|press|type|scroll|select|drag|move|copy|send|buy|change|set|switch|unmute|mute|record|disconnect|minimi[sz]e|maximi[sz]e|sign in to|log in to|sign out of|log out of";

/** Everyday words that ask for something on the PC only when the sentence begins with them. */
const SOFT_VERBS = /^(?:exit|leave|move|copy|send|buy|change|set|switch|unmute|mute|record|disconnect)\b/;
const SOFT = /^(?:exit|leave|move|copy|send|buy|change|set|switch|unmute|mute|record|disconnect)$/;
/** Other ways a sentence for the PC begins. */
const DOING = new RegExp(`^(?:${PC_VERBS}|find|check|search|look|show|make|create|write|put|save|rename|clean|clear|empty|read|use|add|sort)\\b`);
/** What those words mean the app by. */
const APP_THINGS =
  /\b(?:full ?screen|window(?:ed)? mode|quality|bitrate|resolution|fps|frame ?rate|hdr|server|region|reserve|stream|bar|feedback|storage|reminder|hours|replay|last (?:\d+ )?(?:seconds?|minutes?)|mic(?:rophone)?|mouse mode|from (?:my |the )?(?:mac|pc)|files? to (?:my |the )?pc)\b/;

const wordCount = (q: string) => q.split(" ").length;
const QUESTION = /^(how|why|what|when|where|which|who|whose|does|do|did|is|are|was|were|can i|could i|should i|shall i|will|am i|have i)\b/;
/** The rules look for single words. In a longer sentence such a word is seldom what it is about. */
const LONG = 12;

/** The PC's own sound, said in a word or two. "No sound" stays a question for the rules. */
const PC_SOUND =
  /^(?:please )?(?:mute|unmute|sound (?:on|off)|louder|quieter|(?:next|previous) (?:song|track)|(?:mute|unmute) (?:it|the sound)|turn it (?:up|down))(?: please)?$/;

/** True when the sentence asks for something to be done on the cloud PC. */
function isPcJob(q: string): boolean {
  if (!q) return false;

  // Saying something doesn't work is a question for the rules, not a job. "Open Chrome and see why …" is one.
  if (!/^(?:open|launch|go to|click|find out)\b/.test(q) && /\b(?:doesn'?t|does not|isn'?t|is not|won'?t|don'?t|not)\s+work(?:ing)?\b/.test(q)) return false;

  // "Run at 120 fps" is the app's own picture; "download the 50 mb file" is not.
  if (wantedPicture(q) && wordCount(q) <= 8 && !/\b(download|file|zip|video|movie|youtube|obs|game)\b/.test(q)) return false;

  // Hinglish: "steam kholo", "chrome band karo", "pc band karo".
  if (HINGLISH_PC.test(q)) {
    if (/\b(pc|computer|laptop|system|windows)\b/.test(q)) return false;
    if (/\b(mic|microphone|awaaz|awaz)\b/.test(q) && !/\b(volume|gaana|music|songs?)\b/.test(q)) return false;
    if (
      /\b(settings|history|speed ?test|logs?|shortcuts?|controller|account|updates?|plan|time|samay|games?)\b/.test(q) &&
      !/\b(steam|chrome|youtube|spotify|browser|notepad|folder|file|zip)\b/.test(q)
    ) {
      return false;
    }
    return true;
  }

  let request = q;
  for (let i = 0; i < 6; i += 1) {
    const next = request
      .replace(/^(?:hey|ok|okay|please|vega)\b[\s,]*/, "")
      .replace(/^(?:can you|could you|would you|will you)\s+/, "")
      .replace(/^switch (on|off)\b/, "turn $1")
      .trim();
    if (next === request) break;
    request = next;
  }

  // Searching and browsing on the PC.
  if (/^(?:search|google)\b/.test(request)) return true;
  if (/\b(search|google|look up|look for|find)\b.*\b(on google|google|youtube|on the web|online|internet)\b/.test(request)) {
    return true;
  }
  if (
    WEB_SITES.test(request) &&
    /\b(open|launch|start|play|watch|search|visit|go to|browse|download|install|check|subscribe|like|comment|message|call|join|order|buy)\b/.test(request)
  ) {
    return true;
  }

  // Music and videos on the PC.
  if (
    !/\brecord(?:ing)?\b|\breplay\b/.test(request) &&
    /\b(play|pause|resume|stop|skip|next|previous)\b.*\b(music|songs?|video|movie|film|playlist|album|track|audio)\b/.test(request)
  ) {
    return true;
  }

  // Writing, sending or reading mail on the PC.
  if (
    !/^(how|why|what|when|where|which|who|whose|does|do|is|are|can i)\b/.test(request) &&
    /\b(write|send|check|read|compose)\b.*\b(e-?mail|inbox|message|messages)\b/.test(request)
  ) {
    return true;
  }

  // A question about how things work belongs to the rules or the AI, not an action.
  if (/^(how|why|what|when|where|which|who|whose|does|do|did|is|are|was|were|can i|could i|should i|shall i|will my|am i|have i)\b/.test(request)) {
    return false;
  }

  // Buying more plan time is the app's own.
  if (/\bbuy\b.*\b(hours?|time|minutes?|plans?|subscriptions?)\b/.test(request)) return false;

  // "On my PC" says plainly where it happens; starting or stopping the PC itself is still the app's.
  if (/\bon (?:my|the) pc\b|\bon windows\b/.test(request)) {
    const startingOrStopping =
      /\b(?:start|stop|shut ?down|restart|reboot|boot|turn (?:it |my pc |the pc )?(?:on|off)|power (?:on|off)|chalu|band|bandh)\b/.test(request) &&
      /\b(?:pc|computer|laptop|system)\b/.test(request);
    if (!startingOrStopping && (DOING.test(request) || SOFT_VERBS.test(request))) return true;
  }

  // The PC's own settings, places and looks.
  if (PC_SYSTEM.test(request)) return true;
  if (
    /\b(change|set|use|switch|apply|make)\b.*\b(wallpaper|desktop background|lock screen|dark mode|light mode|taskbar|desktop icons)\b/.test(request)
  ) {
    return true;
  }

  // Mouse and touchpad settings on the cloud PC.
  if (
    /\b(change|set|adjust|lower|raise|increase|decrease|turn (?:up|down))\b.*\bmouse\s+(?:speed|sensitivity|acceleration|buttons?|settings)\b/.test(request)
  ) {
    return true;
  }

  // Sound and brightness on the cloud PC.
  if (/\b(set|change|put|turn|lower|raise|increase|decrease|bump|adjust|max|maximize)\b.*\b(volume|brightness)\b/.test(request)) return true;
  if (/\b(volume|brightness)\b.*\b(to|at)\s*\d/.test(request)) return true;
  if (/\b(volume|brightness)\s+(up|down|higher|lower)\b/.test(request)) return true;
  if (/\b(mute|unmute|muted)\s+(?:the\s+)?(?:pc|computer|windows|laptop|system)\b/.test(request)) return true;

  // Files and folders on the PC.
  if (
    /\b(make|create|new)\s+(?:a\s+|an\s+|the\s+|my\s+)?(?:new\s+)?(?:folder|directory|file|text file|document|shortcut|note|zip|archive)\b/.test(request)
  ) {
    return true;
  }
  if (
    /\b(delete|remove|rename|move|copy|open|empty|clear|unzip|extract|zip)\b.*\b(file|files|folder|folders|directory|directories|zip|rar|archive|document|documents|photo|photos|pictures? folder|videos?|downloads|desktop|recycle bin|drive|disk|local disk)\b/.test(request)
  ) {
    return true;
  }
  if (
    /\b(go to|go into|open|navigate to|show me)\s+(?:the\s+|my\s+)?(?:downloads|desktop|documents|pictures|videos|music folder|recycle bin|this pc|my computer|file explorer|local disk|drive c)\b/.test(request)
  ) {
    return true;
  }

  // Starting and stopping the PC itself is the app's, in any word order.
  if (
    /\b(start|stop|shut ?down|boot|restart|reboot|chalu|band|bandh|on karo|off karo)\b/.test(request) &&
    /\b(pc|computer|laptop|system)\b/.test(request) &&
    !/\b(steam|chrome|youtube|spotify|folder|file|zip|desktop|volume|brightness|wallpaper|sleep|hibernate)\b/.test(request)
  ) {
    return false;
  }

  const verbMatch = new RegExp(`\\b(${PC_VERBS})\\b(.*)$`).exec(request);
  if (!verbMatch) return false;
  const verb = verbMatch[1];
  let target = verbMatch[2].trim();
  for (let i = 0; i < 3; i += 1) {
    const next = target.replace(/^(?:the|a|an|my|some|this|that|up|new|please)\b[\s,]*/, "").trim();
    if (next === target) break;
    target = next;
  }
  if (!target && !/^close (?:this|that|it)$/.test(request)) return false;

  if (SOFT.test(verb) && !WEB_SITES.test(request) && (!SOFT_VERBS.test(request) || APP_THINGS.test(target))) return false;
  if (/^(?:small stream|web search)\b/.test(target)) return false;
  // "Close this" means the window in front.
  if (verb === "close" && /^close (?:this|that|it)\b/.test(request)) return true;

  const stopVerb = /^(stop|shut down|turn off|turn on)$/.test(verb);
  if (verb === "start" && /^(?:it|now|again)\b/.test(target)) return false;
  if (stopVerb && (/^(?:it|that|this)\b/.test(target) || /^windows\b/.test(target))) return false;
  if (/^(open|go to|take me to|navigate to)$/.test(verb) && /^(?:games|game list|game page)\b/.test(target)) return false;
  if (verb === "record" && /^(?:stream|video|screen|gameplay|clip)\b/.test(target)) return false;
  if (/^(update|upgrade)$/.test(verb) && /^(?:app|this app|antcloud|vega)\b/.test(target)) return false;
  if (APP_WORDS.test(target)) return false;
  return true;
}

/** Asks what the PC shows. The same rule as `asksAboutScreen` in the Mac app's Instant.swift. */
function asksAboutScreen(q: string): boolean {
  if (/\b(?:black|blank|frozen|freez\w*|blurry|lag\w*|stutter\w*|flicker\w*|resolution|full ?screen|bright\w*|antcloud)\b/.test(q)) return false;
  return (
    /\b(?:what|what'?s|who|which|read|describe|explain|translate|summari[sz]e)\b.*\b(?:on|at|in) (?:my|the|this) (?:screen|page|window)\b/.test(q) ||
    /\bwhat (?:am i looking at|do you see|can you see)\b/.test(q) ||
    /\b(?:read|describe|explain|translate|summari[sz]e) (?:my|the|this) (?:screen|page|window)\b/.test(q)
  );
}

/** Answers a typed question from the app's own rules, or says plainly that she can't. */
export function answer(question: string, n: NovaState, mac: boolean, helper: VegaHelper = OFF): VegaReply {
  const q = cleanQuestion(question);
  return ruleReply(q, n, mac, helper) ?? unknownReply(false);
}

/**
 * What to do with a sentence: answer it from the app's own rules, or hand it
 * to the AI helper (a job on the PC, or a question the rules can't answer).
 * `sure` is false only when the rules themselves do not know the answer.
 */
export function understand(question: string, n: NovaState, mac: boolean, helper: VegaHelper = OFF): VegaUnderstanding {
  const q = cleanQuestion(question);

  if (isPcJob(q) || (helper.ready && n.snapshot.state === "Streaming" && PC_SOUND.test(q))) {
    if (!helper.ready) return { kind: "reply", reply: setupReply(), sure: true };
    const state = n.snapshot.state;
    if (state === "Streaming") return { kind: "hand", as: "pc" };
    if (state === "Ready" || state === "KeepAlive" || state === "Starting" || state === "Booting" || state === "Connecting") {
      return { kind: "reply", reply: streamNeededReply(), sure: true };
    }
    return { kind: "reply", reply: pcOffReply(n), sure: true };
  }

  // What the PC shows now only a look at it can tell. The bar does that look.
  if (helper.ready && n.snapshot.state === "Streaming" && asksAboutScreen(q)) return { kind: "hand", as: "ask" };

  const rule = ruleReply(q, n, mac, helper);
  // What is on the PC only the PC can tell.
  const looks = /\bon (?:my|the) pc\b/.test(q) && /\b(?:running|installed|storage|disk|space|files?|folders?|downloads?|apps?|programs?)\b/.test(q);
  if (rule && helper.ready && (looks || wordCount(q) > LONG)) {
    // isPcJob already said this is not a job on the PC, so a long sentence is a question.
    return { kind: "hand", as: "ask" };
  }
  if (rule) return { kind: "reply", reply: rule, sure: true };
  if (helper.ready) return { kind: "hand", as: "ask" };
  return { kind: "reply", reply: unknownReply(true), sure: false };
}

/** Three questions that fit the moment. */
export function suggestions(n: NovaState, helper?: VegaHelper): string[] {
  const ready = helper?.ready === true;
  if (n.snapshot.state === "Streaming") {
    return ready
      ? ["Open Steam", "Why does it lag?", "Turn on my microphone"]
      : ["Why does it lag?", "How do I lock the mouse?", "Turn on my microphone"];
  }
  if (n.snapshot.state === "KeepAlive") return ["How much time is left?", "How do I leave the stream?", "How much data do I use?"];
  return ["How much time do I have?", "Is my internet fast enough?", "How do I leave the stream?"];
}
