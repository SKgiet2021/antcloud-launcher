"use client";

import { useEffect, useLayoutEffect, useRef, useState, type FocusEvent, type ReactNode } from "react";
import {
  BridgeEvents,
  BridgeMethods,
  isNovaBridge,
  type NovaBridge,
} from "@/bridge/types";
import { failureText } from "@/lib/nova/failureText";
import { calm } from "@/lib/nova/motion";
import { Btn, Dot } from "./ui";
import "./SecondDisplayPilot.css";

export type SecondDisplayState =
  | "idle"
  | "notReady"
  | "needsPairing"
  | "pairing"
  | "starting"
  | "running"
  | "stopping";

export type SecondDisplayStatus = {
  running?: boolean;
  pid?: number | null;
  address?: string | null;
  error?: string | null;
  state?: SecondDisplayState | string;
  pin?: string | null;
  reason?: string | null;
};

const RUNNING_NOTE =
  "The second screen has its own window. Just move the pointer between the two.";

const REASON_TEXT: Record<string, string> = {
  pcOff: "Start your PC first.",
  linkOff: "The private link isn't connected yet.",
  noServer: "The second display isn't set up on your PC yet.",
  noPicture: "Your PC needs its display driver first.",
};

const PAIR_STEPS = [
  "On your PC, open https://localhost:48990 in the browser.",
  "Sign in there, and choose PIN.",
  "Type this number.",
];

const CERT_NOTE = "The browser on your PC shows a safety warning for this page. That is normal here.";

function isStatus(value: unknown): value is SecondDisplayStatus {
  return !!value && typeof value === "object";
}

/**
 * The second display: a second window with its own virtual screen of the PC.
 * Shows the pairing steps when it needs pairing, and works with the same
 * bridge on Windows and on the Mac.
 */
export function SecondDisplayPilot({ enabled = true }: { enabled?: boolean }) {
  const [bridge] = useState<NovaBridge | null>(() => {
    if (typeof window === "undefined") return null;
    const candidate = (window as unknown as { nova?: unknown }).nova;
    return isNovaBridge(candidate) ? candidate : null;
  });
  const [status, setStatus] = useState<SecondDisplayStatus | null>(null);
  const [pending, setPending] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);

  const alive = useRef(true);
  const inFlight = useRef<string | null>(null);
  const [cancelling, setCancelling] = useState(false);
  const requestSeq = useRef(0);
  const eventSeq = useRef(0);

  const rootRef = useRef<HTMLDivElement>(null);
  const cardRef = useRef<HTMLDivElement>(null);
  const cardHeight = useRef<number | null>(null);
  const growAnim = useRef<Animation | null>(null);
  const buttonRef = useRef<HTMLButtonElement>(null);
  const pinRef = useRef<HTMLDivElement>(null);
  const prevPhase = useRef<string | null>(null);
  const pinFocused = useRef(false);
  const focusInside = useRef(false);
  const wantButtonFocus = useRef(false);

  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);

  useEffect(() => {
    if (!bridge) return;
    const eventsAtStart = eventSeq.current;
    const take = (value: unknown) => {
      if (!alive.current || !isStatus(value)) return;
      eventSeq.current += 1;
      setStatus(value);
      setActionError(null);
    };
    const off = bridge.on(BridgeEvents.secondDisplayChanged, take);
    // A build without the feature simply hides the action. An answer that
    // comes after a newer event is older news and is dropped.
    void bridge
      .invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayStatus)
      .then(
        (value) => {
          if (!alive.current || eventSeq.current !== eventsAtStart || !isStatus(value)) return;
          setStatus(value);
        },
        () => {},
      );
    return () => {
      off();
      alive.current = false;
    };
  }, [bridge]);

  const hasState = typeof status?.state === "string";
  const phase: string | null = hasState ? (status!.state as string) : null;
  const pinText =
    phase === "pairing" && status?.pin != null ? String(status.pin).trim() : "";
  const pinDigits = pinText ? pinText.slice(0, 4).split("") : [];

  useEffect(() => {
    const prev = prevPhase.current;
    prevPhase.current = phase;
    if (phase === "pairing" && pinDigits.length > 0) {
      if (!pinFocused.current) {
        pinFocused.current = true;
        focusInside.current = true;
        pinRef.current?.focus();
        // The steps stand below the number: bring the whole card into view, not just the number.
        cardRef.current?.scrollIntoView?.({ block: "nearest" });
      }
      return;
    }
    if (prev === "pairing" && phase !== "pairing") {
      pinFocused.current = false;
      if (focusInside.current) {
        focusInside.current = false;
        wantButtonFocus.current = true;
      }
    }
  }, [phase, pinDigits.length]);

  // Back to the main button once it can take focus again.
  useEffect(() => {
    if (!wantButtonFocus.current || phase === "pairing") return;
    const button = buttonRef.current;
    if (button && !button.disabled) {
      wantButtonFocus.current = false;
      button.focus();
    }
  }, [phase, pending]);

  // Clicking outside the card means the person moved on; do not pull focus back later.
  useEffect(() => {
    if (phase !== "pairing") return;
    const onDown = (event: PointerEvent) => {
      if (!rootRef.current?.contains(event.target as Node)) focusInside.current = false;
    };
    document.addEventListener("pointerdown", onDown, true);
    return () => document.removeEventListener("pointerdown", onDown, true);
  }, [phase]);

  const onFocus = (event: FocusEvent<HTMLDivElement>) => {
    if (rootRef.current?.contains(event.target as Node)) focusInside.current = true;
  };
  const onBlur = (event: FocusEvent<HTMLDivElement>) => {
    const next = event.relatedTarget as Node | null;
    if (next && !rootRef.current?.contains(next)) focusInside.current = false;
  };

  const run = async (method: string) => {
    // Opening and pairing answer only at their end, so closing may overtake them; nothing else may.
    const closing = method === BridgeMethods.secondDisplayStop;
    if (!bridge || (inFlight.current && (!closing || inFlight.current === method))) return;
    inFlight.current = method;
    setPending(true);
    if (closing) setCancelling(true);
    const seq = ++requestSeq.current;
    const eventsAtStart = eventSeq.current;
    try {
      const next = await bridge.invoke<SecondDisplayStatus>(method);
      if (!alive.current || seq !== requestSeq.current || eventSeq.current !== eventsAtStart) return;
      if (isStatus(next)) {
        setStatus(next);
        setActionError(null);
      }
    } catch (error) {
      if (!alive.current || seq !== requestSeq.current || eventSeq.current !== eventsAtStart) return;
      setActionError(failureText(error));
    } finally {
      // An overtaken request that ends later leaves the newer one's state alone.
      if (seq === requestSeq.current) {
        inFlight.current = null;
        if (alive.current) {
          setPending(false);
          setCancelling(false);
        }
      }
    }
  };

  const statusError =
    actionError ??
    (typeof status?.error === "string" && status.error.trim() ? status.error.trim() : null);

  // The card changes size between states; let it grow or shrink calmly.
  useLayoutEffect(() => {
    const el = cardRef.current;
    if (!el) return;
    const next = el.offsetHeight;
    const prev = cardHeight.current;
    cardHeight.current = next;
    growAnim.current?.cancel();
    growAnim.current = null;
    el.style.overflow = "";
    if (prev == null || prev === next || calm() || typeof el.animate !== "function") return;
    if (prev <= 0 || next <= 0) return;
    try {
      el.style.overflow = "hidden";
      const anim = el.animate(
        [{ height: `${prev}px` }, { height: `${next}px` }],
        { duration: 240, easing: "cubic-bezier(0.22, 1, 0.36, 1)" },
      );
      const done = () => {
        if (growAnim.current === anim) {
          growAnim.current = null;
          el.style.overflow = "";
          // Only now does the pairing card have its full height.
          if (pinRef.current) el.scrollIntoView?.({ block: "nearest" });
        }
      };
      anim.onfinish = done;
      anim.oncancel = done;
      growAnim.current = anim;
    } catch {
      el.style.overflow = "";
    }
  }, [hasState, phase, pending, statusError, pinText]);

  if (!bridge) return null;

  // Hosts without a state field keep the plain start/stop button.
  if (!hasState) {
    const running = !!status?.running;
    return (
      <div className="second-display">
        <Btn
          variant="ghost"
          className="btn-sm"
          disabled={pending || (!enabled && !running)}
          aria-busy={pending}
          onClick={() =>
            void run(running ? BridgeMethods.secondDisplayStop : BridgeMethods.secondDisplayStart)
          }
        >
          {pending ? "Working…" : running ? "Remove second display" : "Add second display"}
        </Btn>
        {statusError ? (
          <p className="second-display-note is-error">{statusError}</p>
        ) : running ? (
          <p className="second-display-note">
            <Dot tone="mint" /> {RUNNING_NOTE}
          </p>
        ) : null}
      </div>
    );
  }

  const stop = () => void run(BridgeMethods.secondDisplayStop);
  const start = () => void run(BridgeMethods.secondDisplayStart);

  let body: ReactNode = null;

  switch (phase) {
    case "idle":
      body = (
        <button
          type="button"
          ref={buttonRef}
          className="btn btn-ghost btn-sm"
          disabled={pending || !enabled}
          aria-busy={pending || undefined}
          onClick={start}
        >
          Add second display
        </button>
      );
      break;

    case "starting":
      body = (
        <>
          <button
            type="button"
            ref={buttonRef}
            className="btn btn-ghost btn-sm"
            disabled
            aria-busy
          >
            Opening…
          </button>
          <Btn variant="quiet" className="btn-sm" disabled={cancelling} onClick={stop}>
            Cancel
          </Btn>
        </>
      );
      break;

    case "running":
      body = (
        <>
          <button
            type="button"
            ref={buttonRef}
            className="btn btn-ghost btn-sm"
            disabled={pending}
            aria-busy={pending || undefined}
            onClick={stop}
          >
            Remove second display
          </button>
          <p className="second-display-note">
            <Dot tone="mint" /> {RUNNING_NOTE}
          </p>
        </>
      );
      break;

    case "stopping":
      body = (
        <button
          type="button"
          ref={buttonRef}
          className="btn btn-ghost btn-sm"
          disabled
          aria-busy
        >
          Closing…
        </button>
      );
      break;

    case "notReady":
      body = (
        <>
          <p
            className={`second-display-note${statusError ? " is-error" : ""}`}
            role="status"
          >
            {statusError ?? REASON_TEXT[status?.reason ?? ""] ?? "The second display isn't ready yet."}
          </p>
          <button
            type="button"
            ref={buttonRef}
            className="btn btn-ghost btn-sm"
            disabled={pending || !enabled}
            aria-busy={pending || undefined}
            onClick={start}
          >
            Try again
          </button>
        </>
      );
      break;

    case "needsPairing":
      body = (
        <>
          <p className="second-display-note">Connect the second display once.</p>
          <button
            type="button"
            ref={buttonRef}
            className="btn btn-ghost btn-sm"
            disabled={pending || !enabled}
            aria-busy={pending || undefined}
            onClick={() => void run(BridgeMethods.secondDisplayPair)}
          >
            Connect
          </button>
        </>
      );
      break;

    case "pairing":
      body = (
        <div className="sd-pair">
          {pinDigits.length > 0 && (
            <div
              ref={pinRef}
              className="sd-pin"
              role="group"
              tabIndex={-1}
              aria-label={`Your PIN: ${pinDigits.join(" ")}`}
            >
              {pinDigits.map((digit, index) => (
                <span key={index} className="sd-pin-digit" aria-hidden="true">
                  {digit}
                </span>
              ))}
            </div>
          )}
          <ol className="sd-steps">
            {PAIR_STEPS.map((step) => (
              <li key={step}>{step}</li>
            ))}
          </ol>
          <p className="sd-cert">{CERT_NOTE}</p>
          <div className="sd-pair-foot">
            <p className="sd-wait" role="status" aria-live="polite">
              <Dot tone="mint" breathe /> Waiting for your PC…
            </p>
            <Btn variant="quiet" className="btn-sm" disabled={cancelling} onClick={stop}>
              Cancel
            </Btn>
          </div>
        </div>
      );
      break;

    default:
      return null;
  }

  return (
    <div
      className="second-display"
      data-state={phase ?? undefined}
      ref={rootRef}
      onFocus={onFocus}
      onBlur={onBlur}
    >
      <div className="sd-card" ref={cardRef}>
        {body}
        {statusError && phase !== "notReady" && (
          <p className="second-display-note is-error" role="alert">
            {statusError}
          </p>
        )}
      </div>
    </div>
  );
}
