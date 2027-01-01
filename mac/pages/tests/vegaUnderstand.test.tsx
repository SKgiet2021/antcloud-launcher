import { describe, expect, it } from "vitest";
import { defaultSettings } from "@/lib/nova/assemble";
import type { NovaState } from "@/lib/nova/mockController";
import {
  answer,
  suggestions,
  understand,
  type VegaHelper,
  type VegaReply,
} from "@/components/nova/vegaBrain";

const NOW = new Date(2026, 11, 24, 20, 0);
const READY: VegaHelper = { on: true, ready: true };
const OFF: VegaHelper = { on: false, ready: false };
const ON_NOT_READY: VegaHelper = { on: true, ready: false };

type Patch = Partial<Omit<NovaState, "snapshot">> & { snapshot?: Partial<NovaState["snapshot"]> };
function state(patch: Patch = {}): NovaState {
  return {
    plan: {},
    now: NOW,
    resetAt: new Date(2026, 11, 30, 9, 0),
    remaining: 1287,
    totalMinutes: 2400,
    reserveMinutes: 60,
    projection: { kind: "none" },
    settings: { ...defaultSettings(), clipboardSync: true },
    stream: null,
    heldSec: 0,
    idleSec: 0,
    capsKnown: false,
    caps: { maxFps: 0 },
    launcherVersion: "1.2.3",
    ...patch,
    snapshot: { state: "Idle", queuePosition: null, streamFailure: null, ...patch.snapshot },
  } as unknown as NovaState;
}

const replyText = (reply: VegaReply) =>
  `${reply.title}. ${reply.text ?? ""} ${(reply.buttons ?? []).map((b) => b.label).join(" ")}`;
const labels = (reply: VegaReply) => (reply.buttons ?? []).map((b) => b.label);

/** Sentences that are jobs on the cloud PC; with a ready helper and a stream they go to the AI. */
const PC_JOBS = [
  "open steam",
  "install cyberpunk",
  "download chrome",
  "close all windows",
  "make a folder called x on the desktop",
  "play some music on youtube",
  "search google for x",
  "set the pc's volume to 30",
  "go to downloads and delete the zip",
  "start elden ring",
  "steam kholo",
  "chrome band karo",
  "youtube kholo",
  "downloads kholo",
  "volume badha do",
  "gaana bajao",
  "steam band karo",
  "open youtube",
  "open chrome",
  "launch minecraft",
  "play a game",
  "uninstall chrome",
  "update chrome",
  "close chrome",
  "close the game",
  "stop the music",
  "pause the video",
  "turn up the volume",
  "lower the volume",
  "mute the pc",
  "set brightness to 50",
  "change the wallpaper",
  "set the wallpaper to a picture",
  "open windows settings",
  "open task manager",
  "open file explorer",
  "open control panel",
  "go to the desktop",
  "open the downloads folder",
  "empty the recycle bin",
  "delete the zip",
  "delete the old folder",
  "create a new folder",
  "rename the file",
  "make a new text file",
  "search the web for cats",
  "google cats",
  "play music",
  "play song",
  "play a movie",
  "watch netflix",
  "write an email to mom",
  "write a message to Sam",
  "check my email",
  "open notepad",
  "run steam",
  "restart chrome",
  "shut down chrome",
  "please open steam",
  "can you open steam",
  "hey vega, open steam",
  "can you set the volume to 30",
  "turn off the music",
  "put the pc's volume to 10",
  "change the volume to 20",
  "set volume to 30",
  "open calculator",
  "close everything",
  "install steam",
  "download firefox",
  "go to documents",
  "open the recycle bin",
  "turn on bluetooth",
  "turn off wifi",
  "search youtube for songs",
  "open gmail",
  "start discord",
  "close spotify",
  "open edge",
  "can you search google for x",
  "can you play some music on youtube",
  "open my browser",
  "open discord",
  "click the third link",
  "type hello and press enter",
  "scroll down to the sound part",
  "press escape",
  "download the 50 mb file",
  "open the picture from yesterday and make it a bit brighter in the photos app",
  // Jobs on the PC that are not the app's own controls.
  "open settings on my pc",
  "exit the game",
  "leave the game",
  "record a voice memo",
  "disconnect my bluetooth headphones",
  "sign out of chrome",
  "change the mouse speed",
  "open mouse settings",
  "open sound settings",
  "turn off windows defender",
  "switch to the next tab",
  "move the window to the left",
  "check my storage space on the pc",
  "set an alarm for 7",
  "send a message on discord",
  "buy a game on steam",
  "copy the first paragraph",
  "unmute the video",
];

/** Sentences the app answers by itself; a ready helper must not hand them to the AI. */
const APP_ANSWERS: Array<[string, string]> = [
  ["how much time do i have left?", "You can play"],
  ["mera time kitna bacha hai", "You can play"],
  ["how much time is left?", "You can play"],
  ["what is my plan", "You can play"],
  ["start my pc", "Ready when you are"],
  ["start", "Ready when you are"],
  ["play", "Ready when you are"],
  ["connect", "Ready when you are"],
  ["pc chalu karo", "Ready when you are"],
  ["stop the pc", "Your PC is off"],
  ["stop", "Your PC is off"],
  ["pc band karo", "Your PC is off"],
  ["is my pc on", "Ready when you are"],
  ["turn off my pc", "Your PC is off"],
  ["turn on my pc", "Ready when you are"],
  ["how do I start my pc", "Ready when you are"],
  ["open settings", "Settings is right here"],
  ["open history", "History is right here"],
  ["open the speed test", "internet"],
  ["open my games", "Your games are right here"],
  ["how do I open my games", "Your games are right here"],
  ["settings kholo", "Settings is right here"],
  ["who are you", "I'm Vega"],
  ["hi", "You can play"],
  ["thanks", "Any time"],
  ["turn on my microphone", "microphone"],
  ["turn off my microphone", "microphone"],
  ["mic band karo", "microphone"],
  ["mute the sound", "No sound?"],
  ["why is there no sound", "No sound?"],
  ["turn off the sound", "No sound?"],
  ["how do i change the volume", "No sound?"],
  ["no sound", "No sound?"],
  ["how do I lock the mouse", "⌃⌥⇧L"],
  ["how do i leave the stream", "⌃⌥⇧Q"],
  ["close the stream", "leave the stream"],
  ["keep my pc on when i leave", "leave the stream"],
  ["can i copy text from my mac", "Copy here"],
  ["how much data does it use", "9 GB an hour"],
  ["my picture is blurry", "20 Mbps"],
  ["use 720p", "Switch to 720p"],
  ["make it 1440p at 120 fps", "Switch to"],
  ["open picture settings", "Picture settings"],
  ["open clipboard settings", "Copy here"],
  ["open recording settings", "Streaming page"],
  ["open controller", "controller"],
  ["is there a shortcut list", "list"],
  ["why is it lagging?", "internet"],
  ["is my internet fast enough?", "internet"],
  ["why is chrome slow", "internet"],
  ["my pc is slow", "internet"],
  ["test my controller", "controller"],
  ["how do i take a screenshot", "Streaming page"],
  ["start recording", "Streaming page"],
  ["record a video", "Streaming page"],
  ["stop recording", "Streaming page"],
  ["what is my account", "Account"],
  ["sign out", "Account"],
  ["what's my email", "Account"],
  ["is there an update", "version"],
  ["update", "version"],
  ["update antcloud", "version"],
  ["how do i install games", "Your games stay"],
  ["my games", "Your games stay"],
  ["games", "Your games stay"],
  ["steam", "Your games stay"],
  // Controls and questions that belong to the app, even when they touch the PC.
  ["open settings", "Settings is right here"],
  ["exit the stream", "leave the stream"],
  ["leave the stream", "leave the stream"],
  ["record the stream", "Streaming page"],
  ["turn off my microphone", "microphone"],
  ["stop my pc", "Your PC is off"],
  ["shut down the pc", "Your PC is off"],
  ["restart the pc", "Your PC is off"],
  ["change the resolution to 1440p", "Switch to 1440p?"],
  ["lock the mouse", "⌃⌥⇧L"],
  ["sign out", "Account"],
  ["check my time left", "You can play"],
  ["buy more hours", "You can play"],
  ["copy and paste doesn't work", "Copy here"],
  ["where is my history", "History is right here"],
];

/** Questions the rules cannot answer: with a ready helper they go to the AI to be asked. */
const UNKNOWN = [
  "what is the meaning of life",
  "tell me a joke",
  "what's the weather",
  "how does web search work",
  "sing me a song",
  "who won the match",
  "what is 2 plus 2",
  "write a poem",
  "summarize this page",
  "translate hello to spanish",
  "what's the capital of france",
  "book a table for two",
  "how do i make a folder",
  "what is the best laptop",
  "explain quantum physics",
  "how do i learn to code",
  "what's new in gaming",
  "order a pizza",
  "draw a cat",
  "what does this mean",
];

describe("understand: the example sentences", () => {
  it("has at least 80 example sentences", () => {
    expect(PC_JOBS.length + APP_ANSWERS.length + UNKNOWN.length).toBeGreaterThanOrEqual(80);
  });

  it.each(PC_JOBS)("%s goes to the AI on the PC", (question) => {
    const outcome = understand(question, state({ snapshot: { state: "Streaming" } }), true, READY);
    expect(outcome, question).toEqual({ kind: "hand", as: "pc" });
  });

  it.each(APP_ANSWERS)("%s is answered by the rules: %s", (question, expected) => {
    const outcome = understand(question, state(), true, READY);
    expect(outcome.kind, question).toBe("reply");
    if (outcome.kind !== "reply") return;
    expect(outcome.sure, question).toBe(true);
    expect(replyText(outcome.reply), question).toContain(expected);
    expect(replyText(outcome.reply), question).not.toContain("once I have an AI service");
  });

  it.each(UNKNOWN)("%s is handed to the AI as a question", (question) => {
    expect(understand(question, state(), true, READY)).toEqual({ kind: "hand", as: "ask" });
  });
});

describe("understand: the tricky pairs", () => {
  it.each([
    ["open steam", "open settings"],
    ["open windows settings", "open history"],
    ["steam kholo", "settings kholo"],
    ["chrome band karo", "pc band karo"],
    ["start elden ring", "start"],
    ["install cyberpunk", "my games"],
    ["play some music on youtube", "play"],
    ["close all windows", "close the stream"],
    ["set the pc's volume to 30", "mute the sound"],
    ["go to downloads and delete the zip", "how much data does it use"],
    ["download chrome", "how much data does it use"],
    ["update chrome", "update"],
    ["make a folder called x on the desktop", "my picture is blurry"],
  ])("tells %s from %s", (pc, app) => {
    const streaming = state({ snapshot: { state: "Streaming" } });
    expect(understand(pc, streaming, true, READY)).toEqual({ kind: "hand", as: "pc" });
    const outcome = understand(app, state(), true, READY);
    expect(outcome.kind).toBe("reply");
  });

  it("keeps bare start, play and connect on the app", () => {
    for (const question of ["start", "play", "connect", "start my pc", "stop the pc"]) {
      const outcome = understand(question, state(), true, READY);
      expect(outcome.kind, question).toBe("reply");
    }
  });
});

describe("understand: the helper is off or not ready", () => {
  it.each([OFF, ON_NOT_READY])("a PC job explains what Vega needs and offers Set up Vega", (helper) => {
    const outcome = understand("open steam", state({ snapshot: { state: "Streaming" } }), true, helper);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind !== "reply") return;
    expect(outcome.sure).toBe(true);
    expect(replyText(outcome.reply)).toContain("AI service");
    expect(replyText(outcome.reply)).toContain("key");
    expect(labels(outcome.reply)).toEqual(["Set up Vega"]);
    expect(outcome.reply.buttons?.[0].act).toEqual({ do: "page", to: "/settings?section=vega" });
  });

  it.each([OFF, ON_NOT_READY])("an unknown question keeps today's reply and adds Set up Vega", (helper) => {
    const outcome = understand("what is the meaning of life", state(), true, helper);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind !== "reply") return;
    expect(outcome.sure).toBe(false);
    expect(outcome.reply.title).toBe("I don't know that one");
    expect(outcome.reply.text).toBe("I know about your time, your PC, the picture, sound and shortcuts.");
    expect(labels(outcome.reply)).toContain("Set up Vega");
    expect(labels(outcome.reply)).toContain("Show the shortcuts");
    expect(labels(outcome.reply)).toContain("Help and logs");
  });

  it("still answers the app's own questions when the helper is off", () => {
    const outcome = understand("how much time do i have left?", state(), true, OFF);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind !== "reply") return;
    expect(outcome.sure).toBe(true);
    expect(outcome.reply.title).toContain("You can play");
  });
});

describe("understand: the PC and the stream", () => {
  it("asks for the PC to run first while it is off, with Start PC", () => {
    for (const pcState of ["Idle", "Cooldown", "Error"] as const) {
      const outcome = understand("open steam", state({ snapshot: { state: pcState } }), true, READY);
      expect(outcome.kind, pcState).toBe("reply");
      if (outcome.kind !== "reply") return;
      expect(outcome.sure).toBe(true);
      expect(outcome.reply.text, pcState).toContain("run first");
      expect(labels(outcome.reply), pcState).toEqual(["Start PC"]);
    }
  });

  it("asks to open the stream first when the PC is on but no stream is open", () => {
    for (const pcState of ["Ready", "KeepAlive", "Starting", "Booting", "Connecting"] as const) {
      const outcome = understand("open steam", state({ snapshot: { state: pcState } }), true, READY);
      expect(outcome.kind, pcState).toBe("reply");
      if (outcome.kind !== "reply") return;
      expect(outcome.sure).toBe(true);
      expect(outcome.reply.title, pcState).toBe("Open the stream first");
      expect(labels(outcome.reply), pcState).toEqual(["Connect"]);
      expect(outcome.reply.buttons?.[0].act).toEqual({ do: "connect" });
    }
  });

  it("hands a PC job over once the stream is open", () => {
    expect(understand("open steam", state({ snapshot: { state: "Streaming" } }), true, READY)).toEqual({
      kind: "hand",
      as: "pc",
    });
  });
});

describe("understand: who she is", () => {
  it("says where PC jobs and hard questions go when the helper is on", () => {
    const outcome = understand("who are you", state(), true, READY);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind !== "reply") return;
    const text = replyText(outcome.reply);
    expect(text).toContain("I'm Vega");
    expect(text).toMatch(/AI service/i);
    expect(text).not.toMatch(/leaves this computer|nothing you ask/i);
  });

  it("says the AI service is used once Vega is set up if the helper is on but not ready", () => {
    const outcome = understand("who are you", state(), true, ON_NOT_READY);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind !== "reply") return;
    const text = replyText(outcome.reply);
    expect(text).toMatch(/AI service/i);
    expect(text).not.toMatch(/leaves this computer|nothing you ask/i);
  });

  it("only promises that nothing leaves when the helper is off", () => {
    const outcome = understand("who are you", state(), true, OFF);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind !== "reply") return;
    const text = replyText(outcome.reply);
    expect(text).toContain("I'm Vega");
    expect(text).toContain("nothing you ask me leaves this computer");
    expect(text).not.toMatch(/AI service/i);
    // The old entry point still answers the same way.
    expect(answer("who are you", state(), true).text).toContain("nothing you ask me leaves this computer");
  });
});

describe("suggestions with the helper", () => {
  it("offers a PC job while streaming with a ready helper", () => {
    const list = suggestions(state({ snapshot: { state: "Streaming" } }), READY);
    expect(list).toHaveLength(3);
    expect(list).toContain("Open Steam");
  });

  it("does not offer a PC job without a ready helper or without a stream", () => {
    expect(suggestions(state({ snapshot: { state: "Streaming" } }), OFF)).not.toContain("Open Steam");
    expect(suggestions(state({ snapshot: { state: "Streaming" } }), ON_NOT_READY)).not.toContain("Open Steam");
    expect(suggestions(state(), READY)).not.toContain("Open Steam");
  });

  it("keeps the present suggestions otherwise", () => {
    expect(suggestions(state({ snapshot: { state: "Streaming" } }))).toEqual([
      "Why does it lag?",
      "How do I lock the mouse?",
      "Turn on my microphone",
    ]);
    expect(suggestions(state())).toEqual([
      "How much time do I have?",
      "Is my internet fast enough?",
      "How do I leave the stream?",
    ]);
  });
});

describe("the app's own words stay the app's", () => {
  it.each([
    ["run at 120 fps", "Switch to 120 fps?"],
    ["play at 1440p", "Switch to 1440p?"],
    ["start it", ""],
    ["minimize the stream", "leave the stream"],
    ["I can't hear any sound", "No sound?"],
  ])("%s", (question, words) => {
    const outcome = understand(question, state({ snapshot: { state: "Streaming" } }), true, READY);
    expect(outcome.kind).toBe("reply");
    if (outcome.kind === "reply") expect(replyText(outcome.reply)).toContain(words);
  });

  it("gives a long question to the AI, not to one word in it", () => {
    const question = "why does my friend's game show a different time of day than mine when we play together";
    expect(understand(question, state(), true, READY)).toEqual({ kind: "hand", as: "ask" });
  });

  it("gives a long sentence to the AI to ask even while the stream is open", () => {
    const question =
      "tell me how many hours i have left before my plan resets at the end of the week and i lose it";
    expect(understand(question, state({ snapshot: { state: "Streaming" } }), true, READY)).toEqual({
      kind: "hand",
      as: "ask",
    });
  });

  it.each([
    "turn on web search",
    "turn on live conversation",
    "ask before every step",
    "vega settings",
    "open vega settings",
  ])(
    "answers %s with the way to Vega settings",
    (question) => {
      const outcome = understand(question, state(), true, READY);
      expect(outcome.kind).toBe("reply");
      if (outcome.kind !== "reply") return;
      expect(outcome.sure).toBe(true);
      expect(outcome.reply.text).toBeTruthy();
      expect(outcome.reply.buttons).toHaveLength(1);
      expect(outcome.reply.buttons?.[0].label).toBeTruthy();
      expect(outcome.reply.buttons?.[0].act).toEqual({ do: "page", to: "/settings?section=vega" });
    },
  );
});

describe("everyday words that could mean the app or the PC", () => {
  const streaming = state({ snapshot: { state: "Streaming" } });
  it.each([
    "switch to full screen", "exit full screen", "switch to windowed mode", "change the quality", "change the bitrate",
    "set the bitrate to 50", "change the fps", "mute the stream", "mute my mic", "switch on my mic", "switch off my pc",
    "switch off the pc", "disconnect from my pc", "record the last 30 seconds", "set the reserve to 30 minutes",
    "there is no sound on my pc", "buy storage",
  ])("%s is the app's", (text) => {
    expect(understand(text, streaming, true, READY).kind).toBe("reply");
  });
  it.each([
    "exit steam", "leave the match", "switch to chrome", "change the language", "mute the video", "restart the game",
    "record a voice memo", "close this", "copy the link", "open chrome and check why my mic isn't working",
  ])("%s is for the PC", (text) => {
    expect(understand(text, streaming, true, READY)).toEqual({ kind: "hand", as: "pc" });
  });
  it.each(["what is running on my pc", "how much storage is left on my pc", "restart the stream", "change the server"])(
    "%s goes to the AI as a question", (text) => {
      expect(understand(text, streaming, true, READY)).toEqual({ kind: "hand", as: "ask" });
    });
  it("never offers to stop the PC when a game should restart", () => {
    const out = understand("how do i restart the game", streaming, true, READY);
    expect(out.kind === "reply" ? out.reply.title : "").not.toMatch(/stop your PC/);
  });
});

describe("what the PC shows", () => {
  const live = state({ snapshot: { state: "Streaming" } });
  it("is looked at while the stream is open", () => {
    for (const q of ["what is on my screen right now?", "read this page", "what am i looking at?"]) {
      expect(understand(q, live, true, READY), q).toEqual({ kind: "hand", as: "ask" });
    }
  });
  it("leaves complaints about the picture to the rules", () => {
    for (const q of ["why is the picture on my screen blurry"]) {
      expect(understand(q, live, true, READY).kind, q).toBe("reply");
    }
  });
});

it("takes a short word about the PC's sound as a job", () => {
  const live = state({ snapshot: { state: "Streaming" } });
  for (const q of ["mute", "Unmute", "louder", "next song"]) {
    expect(understand(q, live, true, READY), q).toEqual({ kind: "hand", as: "pc" });
  }
  expect(understand("no sound", live, true, READY).kind).toBe("reply");
});
