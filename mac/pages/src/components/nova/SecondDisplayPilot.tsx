"use client";

import { useEffect, useState } from "react";
import {
  BridgeEvents,
  BridgeMethods,
  isNovaBridge,
  type NovaBridge,
} from "@/bridge/types";
import { failureText } from "@/lib/nova/failureText";
import { usePlatform } from "@/lib/nova/platform";
import { Btn, Dot } from "./ui";

type SecondDisplayStatus = {
  running: boolean;
  pid?: number | null;
  address?: string | null;
  error?: string | null;
};

/**
 * Opt-in second display. The host starts a separate Moonlight window pointed
 * at Apollo on the VM's Tailscale address; closing it stops the Apollo app so
 * the virtual monitor detaches instead of staying Paused.
 *
 * Only rendered when the WebView2 host bridge exists (the mock/demo build has
 * no second display).
 */
export function SecondDisplayPilot({ enabled = true }: { enabled?: boolean }) {
  const mac = usePlatform();
  const [bridge] = useState<NovaBridge | null>(() => {
    if (typeof window === "undefined") return null;
    const candidate = (window as unknown as { nova?: unknown }).nova;
    return isNovaBridge(candidate) ? candidate : null;
  });
  const [status, setStatus] = useState<SecondDisplayStatus | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (mac || !bridge) return;
    let alive = true;

    void bridge
      .invoke<SecondDisplayStatus>(BridgeMethods.secondDisplayStatus)
      .then((value) => {
        if (alive) setStatus(value);
      })
      .catch(() => {
        // A build without the feature simply hides the action.
      });

    const off = bridge.on(BridgeEvents.secondDisplayChanged, (payload) => {
      if (alive) setStatus(payload as SecondDisplayStatus);
    });

    return () => {
      alive = false;
      off();
    };
  }, [bridge, mac]);

  if (mac) {
    return (
      <div className="second-display">
        <Btn variant="ghost" className="btn-sm" disabled>
          Second display, coming later
        </Btn>
      </div>
    );
  }

  if (!bridge) return null;

  const running = !!status?.running;
  const toggle = async () => {
    setBusy(true);
    try {
      const next = await bridge.invoke<SecondDisplayStatus>(
        running ? BridgeMethods.secondDisplayStop : BridgeMethods.secondDisplayStart,
      );
      setStatus(next);
    } catch (error) {
      setStatus({ running, error: failureText(error) });
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="second-display">
      <Btn
        variant="ghost"
        className="btn-sm"
        disabled={busy || (!enabled && !running)}
        aria-busy={busy}
        onClick={() => void toggle()}
      >
        {busy
          ? "Working…"
          : running
            ? "Remove second display"
            : "Add second display"}
      </Btn>
      {status?.error ? (
        <p className="second-display-note is-error">{status.error}</p>
      ) : running ? (
        <p className="second-display-note">
          <Dot tone="mint" /> The second screen has its own window. Just move the pointer between
          the two.
        </p>
      ) : null}
    </div>
  );
}
