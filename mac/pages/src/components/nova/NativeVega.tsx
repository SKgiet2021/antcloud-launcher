"use client";

import { useEffect, useRef, useSyncExternalStore } from "react";
import { failureText } from "@/lib/nova/failureText";
import { usePlatform } from "@/lib/nova/platform";
import { toast, useNova } from "@/lib/nova/useNova";
import { vegaAsk } from "@/lib/nova/vega";
import { currentHelper, refreshHelper, subscribeHelper } from "@/lib/nova/vegaHelper";
import { useVegaAct } from "./useVegaAct";
import { understand, type VegaAct, type VegaHelper } from "./vegaBrain";

/** Every helper state the rules can see, to tell whether the helper decides an answer. */
const HELPER_STATES: readonly VegaHelper[] = [
  { on: false, ready: false },
  { on: true, ready: false },
  { on: true, ready: true },
];

export interface NativeVegaAnswer {
  title: string;
  text: string;
  buttons: string[];
}

declare global {
  interface Window {
    antcloudVega?: {
      answer: (text: string) => NativeVegaAnswer | null;
      press: (index: number) => void;
    };
  }
}

/**
 * The Mac's floating bar talks to the page through `window.antcloudVega`.
 * This component is always mounted, so the bar gets an answer even when her
 * panel is closed. Only replies the rules surely know are answered here.
 */
export function NativeVega() {
  const n = useNova();
  const mac = usePlatform();
  const helper = useSyncExternalStore(subscribeHelper, currentHelper, currentHelper);
  const { act, mic } = useVegaAct();
  const newest = useRef<VegaAct[]>([]);
  const live = useRef({ n, mac, helper, act, mic });
  live.current = { n, mac, helper, act, mic };

  useEffect(() => {
    let helperKnown = false;
    void refreshHelper().finally(() => {
      helperKnown = true;
    });
    const onFocus = () => void refreshHelper();
    window.addEventListener("focus", onFocus);
    document.addEventListener("visibilitychange", onFocus);

    const askFromBar = (question: string) => {
      const current = live.current;
      const outcome = understand(question, current.n, current.mac, current.helper);
      if (outcome.kind === "reply") {
        if (outcome.reply.mood === "alert") toast.error(outcome.reply.title, outcome.reply.text);
        else toast.ok(outcome.reply.title, outcome.reply.text);
        return;
      }
      void vegaAsk(question, outcome.as).catch((e: unknown) => {
        toast.error("That didn't work", failureText(e));
      });
    };

    const answer = (text: string): NativeVegaAnswer | null => {
      const current = live.current;
      const question = typeof text === "string" ? text : "";
      let outcome: ReturnType<typeof understand>;
      if (helperKnown) {
        outcome = understand(question, current.n, current.mac, currentHelper());
      } else {
        const outcomes = HELPER_STATES.map((state) => understand(question, current.n, current.mac, state));
        const first = JSON.stringify(outcomes[0]);
        // Until the helper's state has been read, nothing whose answer depends on it is sure.
        if (outcomes.some((item) => JSON.stringify(item) !== first)) {
          newest.current = [];
          return null;
        }
        outcome = outcomes[0];
      }
      if (outcome.kind !== "reply" || !outcome.sure) {
        newest.current = [];
        return null;
      }
      const buttons = (outcome.reply.buttons ?? []).slice(0, 2);
      newest.current = buttons.map((button) => button.act);
      return {
        title: outcome.reply.title,
        text: outcome.reply.text ?? "",
        buttons: buttons.map((button) => button.label),
      };
    };

    const press = (index: number): void => {
      const place = Number(index);
      if (!Number.isInteger(place) || place < 0) return;
      const chosen = newest.current[place];
      if (!chosen) return;
      void live.current.act(chosen, { onAsk: askFromBar });
    };

    window.antcloudVega = { answer, press };
    return () => {
      if (window.antcloudVega?.answer === answer) delete window.antcloudVega;
      window.removeEventListener("focus", onFocus);
      document.removeEventListener("visibilitychange", onFocus);
    };
  }, []);

  return null;
}
