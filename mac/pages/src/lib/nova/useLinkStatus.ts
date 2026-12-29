"use client";

import { useEffect, useState } from "react";
import { BridgeMethods, isNovaBridge, type LinkStatus } from "@/bridge/types";
import { whileShown } from "./onScreen";

/** How often the link state is refreshed while the window can be seen. */
export const LINK_POLL_MS = 3000;

function findBridge() {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

/** The built-in link to the cloud PC, or null while unknown. */
export function useLinkStatus(enabled = true): LinkStatus | null {
  const [status, setStatus] = useState<LinkStatus | null>(null);

  useEffect(() => {
    if (!enabled) return;
    const bridge = findBridge();
    if (!bridge) return;
    let alive = true;
    const read = () =>
      void bridge
        .invoke<LinkStatus>(BridgeMethods.linkStatus)
        .then((value) => alive && setStatus(value))
        .catch(() => alive && setStatus(null));
    read();
    const stop = whileShown(read, LINK_POLL_MS);
    return () => {
      alive = false;
      stop();
    };
  }, [enabled]);

  return status;
}

/** True when the link is not set up, false when it is, null while unknown. */
export function linkNeedsSetup(status: LinkStatus | null): boolean | null {
  if (!status) return null;
  return !status.available || status.state === "sign-in" || status.state === "off";
}
