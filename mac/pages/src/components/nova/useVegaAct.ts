"use client";

import { useNavigate } from "react-router-dom";
import { failureText } from "@/lib/nova/failureText";
import { usePlatform } from "@/lib/nova/platform";
import { goStart, requestStop } from "@/lib/nova/sessionActions";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { micText, useMic } from "./MicSwitch";
import type { VegaAct, VegaReply } from "./vegaBrain";

export interface VegaActHandlers {
  /** Where a reply that belongs in her panel goes. Without it, a toast shows it. */
  onReply?: (reply: VegaReply) => void;
  /** Runs a follow-up question. */
  onAsk?: (question: string) => void | Promise<void>;
}

function toastReply(reply: VegaReply): void {
  if (reply.mood === "alert") toast.error(reply.title, reply.text);
  else toast.ok(reply.title, reply.text);
}

/** The button actions of Vega's panel and of the Mac's floating bar, in one place. */
export function useVegaAct() {
  const n = useNova();
  const mic = useMic();
  const nav = useNavigate();
  const mac = usePlatform();

  const act = async (a: VegaAct, handlers: VegaActHandlers = {}): Promise<void> => {
    const say = handlers.onReply ?? toastReply;
    if (a.do === "ask") {
      if (handlers.onAsk) await handlers.onAsk(a.question);
      return;
    }
    if (a.do === "set") {
      let ok: unknown = false;
      try {
        ok = await Promise.resolve(nova.setSettings(a.patch));
      } catch {
        ok = false;
      }
      say(
        ok === false
          ? { mood: "alert", title: "That was not saved", text: "Try again in a moment." }
          : {
              mood: "cheer",
              title: `Done: ${a.saved}`,
              text: n.snapshot.state === "Streaming" ? "It counts from the next time you connect." : undefined,
            },
      );
      return;
    }
    if (a.do === "mic") {
      const now = await mic.set(a.on);
      say(
        !now || now.state === "error"
          ? { mood: "alert", title: "Your microphone did not switch", text: now ? micText(now, mac) : undefined }
          : {
              mood: now.on ? "cheer" : "idle",
              title: now.on ? "Your microphone is on" : "Your microphone is off",
              text: micText(now, mac),
            },
      );
      return;
    }
    try {
      if (a.do === "page") nav(a.to);
      else if (a.do === "start") goStart(nav);
      else if (a.do === "stop") await requestStop();
      else if (a.do === "connect") await nova.connect(n.settings);
      else if (a.do === "leave") await nova.hideStream();
      else if (a.do === "plans") nova.openPlans();
      else window.dispatchEvent(new Event("nova-show-shortcuts"));
    } catch (e) {
      toast.error("That didn't work", failureText(e));
    }
  };

  return { act, mic };
}
