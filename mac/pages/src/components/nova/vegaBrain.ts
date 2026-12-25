import { daysUntil, fmtDate, fmtDur, fmtMbps, resetText, resolutionLabel } from "@/lib/nova/format";
import { shortcut } from "@/lib/nova/platform";
import { streamFailureText } from "@/lib/nova/streamFailure";
import { CLIPBOARD_HOTKEY, MIC_HOTKEY, MOUSE_MODE_HOTKEY, type StreamResolution, type StreamSettings } from "@/lib/nova/types";
import type { NovaState } from "@/lib/nova/mockController";
import type { VegaMood } from "./VegaFigure";

/* What Vega knows. Plain rules over the app's own numbers: nothing is guessed,
   nothing leaves this computer, and she only offers what the app can really do. */

export type VegaAct =
  | { do: "start" | "stop" | "connect" | "leave" | "plans" | "shortcuts" }
  | { do: "mic"; on: boolean }
  | { do: "page"; to: string }
  | { do: "set"; patch: Partial<StreamSettings>; saved: string }
  | { do: "ask"; question: string };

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
        ? { mood: "working", title: "Every PC is in use", text: `You are number ${queuePosition} in line. Your start goes on by itself.`, buttons: pcButtons(n) }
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

type Topic = [RegExp, (n: NovaState, mac: boolean) => VegaReply];

const keys = (combo: string, mac: boolean) => shortcut(combo, mac);

/** First match wins, so the narrow ones come first. */
const TOPICS: Topic[] = [
  [/\b(who|what) are you\b|your name|are you (an? )?(ai|bot|real)/, () => ({
    mood: "cheer",
    title: "I'm Vega",
    text: "I look after your time, your PC and your picture. I work from the app's own numbers, and nothing you ask me leaves this computer.",
  })],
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
  [/\b(keep|stay|leave|hide|minimi[sz]e|exit|quit|away|afk|brb)\b/, (n, mac) => ({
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
  [/\b(stop|shut ?down|turn (it |my pc |the pc )?off|power off|end)\b/, (n) => {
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
  [/\b(start|play|open|launch|boot|connect|resume|go|turn (it |my pc |the pc )?on|status|on)\b/, (n) =>
    pc(n) ?? { ...time(n), ...(n.remaining > 0 ? { title: "Ready when you are", mood: "cheer" as const, buttons: pcButtons(n) } : {}) }],
];

/** Answers a typed question, or says plainly that she can't. */
export function answer(question: string, n: NovaState, mac: boolean): VegaReply {
  const q = question.toLowerCase().replace(/[’']/g, "'").trim();
  const picture = wantedPicture(q);
  if (picture) {
    const tooFast = n.capsKnown && !!picture.patch.fps && picture.patch.fps > n.caps.maxFps;
    if (tooFast) return { mood: "alert", title: `Your cloud PC goes up to ${n.caps.maxFps} fps`, buttons: [PICTURE] };
    return {
      mood: "happy",
      title: `Switch to ${picture.words}?`,
      text: "It counts from the next time you connect.",
      buttons: [set("Switch", picture.patch, picture.words), PICTURE],
    };
  }
  for (const [match, reply] of TOPICS) if (match.test(q)) return reply(n, mac);
  return {
    mood: "shy",
    title: "I don't know that one",
    text: "I know about your time, your PC, the picture, sound and shortcuts.",
    buttons: [{ label: "Show the shortcuts", act: { do: "shortcuts" } }, page("Help and logs", "/settings?section=help")],
  };
}

/** Three questions that fit the moment. */
export function suggestions(n: NovaState): string[] {
  if (n.snapshot.state === "Streaming") return ["Why does it lag?", "How do I lock the mouse?", "Turn on my microphone"];
  if (n.snapshot.state === "KeepAlive") return ["How much time is left?", "How do I leave the stream?", "How much data do I use?"];
  return ["How much time do I have?", "Is my internet fast enough?", "How do I leave the stream?"];
}
