"use client";

import { useEffect, useId, useRef, useState } from "react";
import { useNavigate } from "react-router-dom";
import { ArrowUp } from "lucide-react";
import { failureText } from "@/lib/nova/failureText";
import { usePlatform } from "@/lib/nova/platform";
import { goStart, requestStop } from "@/lib/nova/sessionActions";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { micText, useMic } from "./MicSwitch";
import { VegaFigure } from "./VegaFigure";
import { answer, insights, suggestions, type VegaAct, type VegaButton, type VegaReply } from "./vegaBrain";

/** Opens her panel from the menu bar or a shortcut. */
export const VEGA_EVENT = "nova-vega";

/** What the dot last pointed at: once seen, it stays away until something else comes up. */
let seen = "";
const topic = (r: VegaReply) => r.title.replace(/\d[\d.hm ]*/g, "");

/**
 * Vega, the assistant. She waits in the title bar as one small button on every
 * page. Her panel says what matters now and answers questions from the app's
 * own numbers; a dot on the button means something needs a look.
 */
export function Vega() {
  const n = useNova();
  const mac = usePlatform();
  const nav = useNavigate();
  const mic = useMic();
  const id = useId();
  const [open, setOpen] = useState(false);
  const [question, setQuestion] = useState("");
  const [reply, setReply] = useState<VegaReply | null>(null);
  const dock = useRef<HTMLDivElement>(null);
  const face = useRef<HTMLButtonElement>(null);
  const field = useRef<HTMLInputElement>(null);

  const [first, ...more] = insights(n, mac);
  const said = reply ?? first;
  const dot = first.urgent && !open && topic(first) !== seen;

  const show = (next: boolean) => {
    seen = first.urgent ? topic(first) : "";
    setOpen(next);
    setReply(null);
    setQuestion("");
  };

  useEffect(() => {
    const toggle = () => {
      setReply(null);
      setOpen((was) => !was);
    };
    window.addEventListener(VEGA_EVENT, toggle);
    return () => window.removeEventListener(VEGA_EVENT, toggle);
  }, []);

  useEffect(() => {
    if (!open) return;
    field.current?.focus();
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

  const ask = (text: string) => {
    if (!text.trim()) return;
    setReply(answer(text, { ...n, settings: { ...n.settings, micOn: mic.status?.on ?? n.settings.micOn } }, mac));
    setQuestion("");
  };

  const act = async (a: VegaAct) => {
    if (a.do === "ask") return ask(a.question);
    if (a.do === "set") {
      const ok = await Promise.resolve(nova.setSettings(a.patch)).catch(() => false);
      setReply(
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
      setReply(
        !now || now.state === "error"
          ? { mood: "alert", title: "Your microphone did not switch", text: now ? micText(now, mac) : undefined }
          : { mood: now.on ? "cheer" : "idle", title: now.on ? "Your microphone is on" : "Your microphone is off", text: micText(now, mac) },
      );
      return;
    }
    show(false);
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
                ask(question);
              }}
            >
              <input
                ref={field}
                value={question}
                onChange={(e) => setQuestion(e.target.value)}
                placeholder="Ask me something, or say 1440p"
                aria-label="Ask Vega"
                maxLength={200}
                spellCheck={false}
              />
              <button type="submit" aria-label="Ask" disabled={!question.trim()}>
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
              {suggestions(n)
                .slice(0, reply ? 3 : 2)
                .map((q) => (
                  <li key={q}>
                    <button type="button" onClick={() => ask(q)}>
                      {q}
                    </button>
                  </li>
                ))}
            </ul>
          </div>
        </section>
      )}
    </div>
  );
}
