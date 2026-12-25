"use client";

import { failureText } from "@/lib/nova/failureText";
import { useCallback, useEffect, useRef, useState, type KeyboardEvent } from "react";
import { nova, toast } from "@/lib/nova/useNova";
import { Btn } from "./ui";

/**
 * Host leave prompt (Ctrl+F9 with leaveAction=Ask). Keep or stop the PC.
 * Focus stays inside the dialog; Escape answers "keep it on".
 */
export function LeaveDialog() {
  const [remember, setRemember] = useState(false);
  const [busy, setBusy] = useState(false);
  const dialogRef = useRef<HTMLDivElement | null>(null);
  const openerRef = useRef<HTMLElement | null>(null);

  const focusables = () =>
    Array.from(
      dialogRef.current?.querySelectorAll<HTMLElement>(
        'button:not([disabled]), input:not([disabled]), [href], [tabindex]:not([tabindex="-1"])',
      ) ?? [],
    );

  const answer = useCallback(
    async (keep: boolean) => {
      if (busy) return;
      setBusy(true);
      try {
        if (remember) {
          const saved = await nova.setSettings({ leaveAction: keep ? "Keep" : "Stop" });
          if (!saved) {
            // Not remembering it must not block what the user asked for now.
            toast.error("Choice not remembered", "You will be asked again next time.");
          }
        }
        const ok = await nova.resolveLeave(keep);
        if (!ok) {
          toast.error("Your choice didn't go through", "Try again.");
        }
      } catch (error) {
        toast.error(
          "Your choice didn't go through",
          failureText(error),
        );
      } finally {
        setBusy(false);
      }
    },
    [busy, remember],
  );

  useEffect(() => {
    openerRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    dialogRef.current?.querySelector<HTMLButtonElement>("#nova-leave-keep")?.focus();
    return () => {
      if (openerRef.current?.isConnected) openerRef.current.focus();
    };
  }, []);

  useEffect(() => {
    const onKeyDown = (event: globalThis.KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        void answer(true);
        return;
      }
      if (event.key !== "Tab") return;
      const items = focusables();
      if (!items.length) return;
      const index = items.indexOf(document.activeElement as HTMLElement);
      let next: number;
      if (event.shiftKey) {
        next = index <= 0 ? items.length - 1 : index - 1;
      } else {
        next = index === -1 || index === items.length - 1 ? 0 : index + 1;
      }
      event.preventDefault();
      items[next].focus();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [answer]);

  return (
    <div
      ref={dialogRef}
      className="scrim leave-scrim"
      role="dialog"
      aria-modal="true"
      aria-labelledby="nova-leave-title"
      tabIndex={-1}
    >
      <div className="modal leave-dialog">
        <h2 id="nova-leave-title" className="leave-title">
          Keep your PC running?
        </h2>
        <p className="leave-body">
          The stream is hidden. If you keep the PC on you can come back in seconds, and it goes on
          using plan time and data.
        </p>
        <label className="leave-remember">
          <input
            type="checkbox"
            checked={remember}
            disabled={busy}
            onChange={(event) => setRemember(event.target.checked)}
          />
          <span>Remember my choice</span>
        </label>
        <div className="leave-actions">
          <Btn
            id="nova-leave-keep"
            variant="primary"
            disabled={busy}
            onClick={() => void answer(true)}
          >
            Keep it on
          </Btn>
          <Btn
            id="nova-leave-stop"
            variant="danger"
            disabled={busy}
            onClick={() => void answer(false)}
          >
            Stop PC
          </Btn>
        </div>
      </div>
    </div>
  );
}