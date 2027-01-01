"use client";

import { useEffect, useRef } from "react";
import { useNavigate } from "react-router-dom";
import { failureText } from "@/lib/nova/failureText";
import { dismissErrorToIdle, goStart, inQueue, requestStop } from "@/lib/nova/sessionActions";
import type { SessionSnapshot, SessionState } from "@/lib/nova/types";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { askMacApp, inMacApp, isMac } from "@/lib/nova/platform";
import { useMic } from "./MicSwitch";
import { VEGA_EVENT } from "./Vega";

/** What the menu bar needs to know to name, tick and grey out its items. */
export interface NativeMenuState {
  signedIn: boolean;
  canStart: boolean;
  /** The cloud PC is on, or on its way. */
  machineOn: boolean;
  /** A start that has no PC yet: every one is in use, or the last session is still ending. */
  waiting: boolean;
  streaming: boolean;
  /** The stream is parked while the PC stays on. */
  kept: boolean;
  recording: "Idle" | "Recording" | "Paused" | "Finalizing";
  microphone: boolean;
  mini: boolean;
}

const MACHINE_ON: SessionState[] = ["Starting", "Booting", "Ready", "Connecting", "Streaming", "KeepAlive"];

const PAGES: Record<string, string> = {
  home: "/",
  history: "/history",
  speedtest: "/speedtest",
  settings: "/settings",
  logs: "/logs",
};

export function isWaiting(snapshot: Pick<SessionSnapshot, "state" | "queuePosition" | "startWaits">): boolean {
  if (snapshot.state === "Booting") return inQueue(snapshot.queuePosition);
  return snapshot.state === "Starting" && (!!snapshot.queuePosition || snapshot.startWaits === true);
}

export function menuState(
  state: SessionState,
  recording: string | undefined,
  microphone: boolean,
  mayStillBeOn = false,
  waiting = false,
  mini = false,
): NativeMenuState {
  return {
    signedIn: state !== "LoggedOut",
    canStart: state === "Idle" || state === "Error",
    machineOn: (MACHINE_ON.includes(state) && !waiting) || (state === "Error" && mayStillBeOn),
    waiting,
    streaming: state === "Streaming",
    kept: state === "KeepAlive",
    recording:
      recording === "Recording" || recording === "Paused" || recording === "Finalizing" ? recording : "Idle",
    microphone,
    mini: state === "Streaming" && mini,
  };
}

/** What the Mac app receives: the menu items, the id it quotes back, and whether a start waits. */
export function appMenuState(
  items: NativeMenuState,
  sessionId: string | undefined,
  snapshotStartWaits: boolean,
): NativeMenuState & { sessionId?: string; startWaits: boolean } {
  return { ...items, sessionId, startWaits: snapshotStartWaits || items.waiting };
}

/**
 * Connects the Mac menu bar to the pages. The app sends "nova-native-command"
 * for a chosen menu item, and hears about changes through "app.menuState".
 */
export function NativeCommands() {
  const nav = useNavigate();
  const n = useNova();
  const mic = useMic();
  const state = n.snapshot.state;
  const recording = n.recording?.state;
  const microphone = mic.status?.on === true;
  const mayStillBeOn = n.snapshot.mayStillBeOn === true;
  const waiting = isWaiting(n.snapshot);
  const sessionId = nova.sessionId;
  const startWaits = n.snapshot.startWaits === true;

  useEffect(() => {
    askMacApp(
      "app.menuState",
      appMenuState(
        menuState(state, recording, microphone, mayStillBeOn, waiting, n.snapshot.miniStream === true),
        sessionId,
        startWaits,
      ),
    );
  }, [state, recording, microphone, mayStillBeOn, waiting, n.snapshot.miniStream, sessionId, startWaits]);

  const run = useRef<(command: string) => void>(() => {});
  useEffect(() => {
    run.current = (command) => {
      const attempt = (title: string, action: () => Promise<unknown>) => {
        void action().catch((e: unknown) =>
          toast.error(title, failureText(e)),
        );
      };
      const signedIn = state !== "LoggedOut";
      const page = PAGES[command];
      if (page) {
        if (signedIn) nav(page);
        return;
      }
      // The sheet can be gone by the time WebKit delivers its answer.
      if (command.startsWith("stop-now:")) {
        if (!nova.sessionId || command !== `stop-now:${nova.sessionId}`) return;
        command = "stop-now";
      } else if (command === "stop-now" && inMacApp()) {
        return;
      }
      switch (command) {
        case "start":
          if (state === "Idle") goStart(nav);
          else if (state === "Error") void dismissErrorToIdle().then(() => goStart(nav));
          break;
        case "stop":
        case "stop-now": // the app has asked already
          if (MACHINE_ON.includes(state) || mayStillBeOn) void requestStop({ ask: command === "stop" });
          break;
        case "return":
          if (state === "KeepAlive") attempt("Stream not opened", () => nova.connect(n.settings));
          break;
        case "record":
          if (recording === "Recording" || recording === "Paused") {
            attempt("Recording not stopped", () => nova.stopRecording());
          } else if (state === "Streaming" && recording !== "Finalizing") {
            attempt("Recording not started", () =>
              nova.startRecording({
                fps: n.settings.recordFps,
                bitrateKbps: n.settings.recordBitrateKbps,
                hardware: n.settings.recordHardware,
                includeMic: n.settings.recordMic,
                includeSystemAudio: n.settings.recordSystemAudio,
                screenshotFormat: n.settings.screenshotFormat,
              }),
            );
          }
          break;
        case "pause":
          if (recording === "Paused") attempt("Recording not resumed", () => nova.resumeRecording());
          else if (recording === "Recording") attempt("Recording not paused", () => nova.pauseRecording());
          break;
        case "screenshot":
          if (state === "Streaming") {
            attempt("Screenshot not saved", async () => {
              const path = await nova.takeScreenshot(n.settings.screenshotFormat);
              toast.ok("Screenshot saved", path ?? "It is in your Antcloud captures folder.");
            });
          }
          break;
        case "microphone":
          void mic.set(!microphone);
          break;
        case "send-clipboard":
          if (state === "Streaming") {
            attempt("Text not sent", async () => {
              const result = await nova.pasteToVm();
              if (!result.ok) throw new Error(result.message);
            });
          }
          break;
        case "small-stream":
          if (isMac() && state === "Streaming") {
            attempt("Small stream not changed", () => nova.setMiniStream(!(n.snapshot.miniStream === true)));
          }
          break;
        case "save-replay":
          if (isMac() && state === "Streaming") {
            attempt("Replay not saved", () => nova.saveReplay());
          }
          break;
        case "vega":
          if (signedIn) window.dispatchEvent(new Event(VEGA_EVENT));
          break;
        case "open-vega-settings":
          if (signedIn) nav("/settings", { state: { section: "vega" } });
          break;
        case "legal":
          nav("/legal");
          break;
        case "shortcuts":
          window.dispatchEvent(new CustomEvent("nova-show-shortcuts"));
          break;
      }
    };
  });

  useEffect(() => {
    const onCommand = (event: Event) => run.current(String((event as CustomEvent).detail));
    window.addEventListener("nova-native-command", onCommand);
    return () => window.removeEventListener("nova-native-command", onCommand);
  }, []);

  return null;
}
