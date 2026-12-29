"use client";

import { useEffect, useId, useRef, useState, useSyncExternalStore } from "react";
import { ArrowUp } from "lucide-react";
import { failureText } from "@/lib/nova/failureText";
import { usePlatform } from "@/lib/nova/platform";
import { vegaAsk } from "@/lib/nova/vega";
import { currentHelper, refreshHelper, subscribeHelper } from "@/lib/nova/vegaHelper";
import { useNova } from "@/lib/nova/useNova";
import { VegaFigure } from "./VegaFigure";
import { useVegaAct } from "./useVegaAct";
import { understand, insights, suggestions, type VegaAct, type VegaButton, type VegaReply } from "./vegaBrain";

/** Opens her panel from the menu bar or a shortcut. */
export const VEGA_EVENT = "nova-vega";

/** What the dot last pointed at: once seen, it stays away until something else comes up. */
let seen = "";
const topic = (r: VegaReply) => r.title.replace(/\d[\d.hm ]*/g, "");

/**
 * Vega, the assistant. She waits in the title bar as one small button on every
 * page. Her panel answers from the app's own numbers and hands jobs on the PC
 * to the AI helper; a dot on the button means something needs a look.
 */
export function Vega() {
  const n = useNova();
  const mac = usePlatform();
  const { act: run, mic } = useVegaAct();
  const helper = useSyncExternalStore(subscribeHelper, currentHelper, currentHelper);
  const id = useId();
  const [open, setOpen] = useState(false);
  const [question, setQuestion] = useState("");
  const [reply, setReply] = useState<VegaReply | null>(null);
  const [sending, setSending] = useState(false);
  const sendingRef = useRef(false);
  const askSeq = useRef(0);
  const dock = useRef<HTMLDivElement>(null);
  const face = useRef<HTMLButtonElement>(null);
  const field = useRef<HTMLInputElement>(null);

  const [first, ...more] = insights(n, mac);
  const said = reply ?? first;
  const dot = first.urgent && !open && topic(first) !== seen;

  const show = (next: boolean) => {
    askSeq.current += 1;
    seen = first.urgent ? topic(first) : "";
    setOpen(next);
    setReply(null);
    setQuestion("");
  };

  useEffect(() => {
    const toggle = () => {
      askSeq.current += 1;
      setReply(null);
      setOpen((was) => !was);
    };
    window.addEventListener(VEGA_EVENT, toggle);
    return () => window.removeEventListener(VEGA_EVENT, toggle);
  }, []);

  useEffect(() => {
    if (!open) return;
    field.current?.focus();
    // Learn whether the AI helper is on and ready without holding up the panel.
    void refreshHelper();
    const away = (e: PointerEvent) => {
      if (!dock.current?.contains(e.target as Node)) show(false);
    };
    // Before the app's own Escape, which would leave the page.
    const escape = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      e.stopImmediatePropagation();
      show(false);
      face.current?.focus();
    };
    window.addEventListener("pointerdown", away);
    window.addEventListener("keydown", escape, true);
    return () => {
      window.removeEventListener("pointerdown", away);
      window.removeEventListener("keydown", escape, true);
    };
  }, [open]);

  const ask = async (text: string) => {
    const trimmed = text.trim();
    if (!trimmed || sendingRef.current) return;
    setQuestion("");
    const current = { ...n, settings: { ...n.settings, micOn: mic.status?.on ?? n.settings.micOn } };
    const outcome = understand(trimmed, current, mac, helper);
    if (outcome.kind === "reply") {
      setReply(outcome.reply);
      return;
    }
    const seq = askSeq.current;
    sendingRef.current = true;
    setSending(true);
    setReply({ mood: "working", title: "On it" });
    try {
      await vegaAsk(trimmed, outcome.as);
      sendingRef.current = false;
      setSending(false);
      // The Mac's floating bar takes over and shows what happens.
      if (askSeq.current === seq) show(false);
    } catch (e) {
      sendingRef.current = false;
      setSending(false);
      if (askSeq.current === seq) {
        setReply({ mood: "alert", title: "That didn't work", text: failureText(e) });
      }
    }
  };

  const act = async (a: VegaAct) => {
    if (a.do === "ask") return ask(a.question);
    if (a.do !== "set" && a.do !== "mic") show(false);
    await run(a, { onReply: (next) => setReply(next) });
  };

  const buttons = (list: VegaButton[] | undefined) =>
    list?.map((b, i) => (
      <button key={b.label} type="button" className="vega-do" data-main={i === 0 || undefined} onClick={() => void act(b.act)}>
        {b.label}
      </button>
    ));

  return (
    <div className="vega-dock" ref={dock}>
      <button
        ref={face}
        type="button"
        className="vega-face"
        aria-label={first.urgent ? `Vega: ${first.title}` : "Ask Vega"}
        title={first.urgent ? first.title : "Ask Vega"}
        aria-expanded={open}
        aria-controls={open ? id : undefined}
        onClick={() => show(!open)}
      >
        <span className="vega-crop">
          <img src={`/vega/cut/vega-${first.mood}.png`} alt="" draggable={false} />
        </span>
        {dot && <i className="vega-dot" aria-hidden="true" />}
      </button>

      {open && (
        <section id={id} className="vega-panel" role="dialog" aria-label="Vega">
          <div className="vega-says">
            <div className="vega-words" role="status" key={said.title}>
              <h2>{said.title}</h2>
              {said.text && <p>{said.text}</p>}
              {!!said.buttons?.length && <div className="vega-dos">{buttons(said.buttons)}</div>}
            </div>
            <VegaFigure mood={said.mood} />
          </div>

          <div className="vega-ask">
            <form
              onSubmit={(e) => {
                e.preventDefault();
                void ask(question);
              }}
            >
              <input
                ref={field}
                value={question}
                onChange={(e) => setQuestion(e.target.value)}
                placeholder={helper.ready ? "Ask me, or tell me what to do on your PC" : "Ask me something, or say 1440p"}
                aria-label="Ask Vega"
                maxLength={200}
                spellCheck={false}
                disabled={sending}
              />
              <button type="submit" aria-label="Ask" disabled={!question.trim() || sending}>
                <ArrowUp size={16} strokeWidth={2.4} />
              </button>
            </form>
            <ul>
              {!reply &&
                more.slice(0, 1).map((m) => (
                  <li key={m.title}>
                    <button type="button" onClick={() => setReply(m)}>
                      {m.title}
                    </button>
                  </li>
                ))}
              {suggestions(n, helper)
                .slice(0, reply ? 3 : 2)
                .map((q) => (
                  <li key={q}>
                    <button type="button" onClick={() => void ask(q)}>
                      {q}
                    </button>
                  </li>
                ))}
            </ul>
          </div>
          {helper.on && <p className="vega-hint">⌃⌥Space brings me up anywhere</p>}
        </section>
      )}
    </div>
  );
}
