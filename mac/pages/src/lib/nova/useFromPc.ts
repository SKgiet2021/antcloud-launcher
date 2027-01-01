"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  BridgeEvents,
  BridgeMethods,
  isNovaBridge,
  type FromPcStatus,
  type NovaBridge,
} from "@/bridge/types";
import { failureText } from "./failureText";
import { toast } from "./useNova";

function findBridge(): NovaBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

function isFromPcStatus(value: unknown): value is FromPcStatus {
  const status = value as Partial<FromPcStatus> | null | undefined;
  return (
    !!status &&
    typeof status === "object" &&
    Array.isArray(status.items) &&
    typeof status.helper === "string"
  );
}

/** Files coming from the PC, or null while unknown. The host pushes changes;
 *  nothing ticks here while the page is hidden behind the stream. */
export function useFromPc() {
  const [bridge] = useState(findBridge);
  const revision = useRef(0);
  const [status, setStatus] = useState<FromPcStatus | null>(null);

  useEffect(() => {
    if (!bridge) return;
    let alive = true;
    const take = (value: unknown) => {
      if (alive && isFromPcStatus(value)) {
        revision.current++;
        setStatus(value);
      }
    };
    const off = bridge.on(BridgeEvents.fromPcChanged, take);
    const initial = revision.current;
    void bridge.invoke<FromPcStatus>(BridgeMethods.fromPcList).then((value) => {
      if (revision.current === initial) take(value);
    }, () => {});
    return () => {
      alive = false;
      off();
    };
  }, [bridge]);

  const cancel = useCallback(
    async (id: string): Promise<FromPcStatus | null> => {
      if (!bridge) return null;
      const request = ++revision.current;
      try {
        const next = await bridge.invoke<FromPcStatus>(BridgeMethods.fromPcCancel, { id });
        if (isFromPcStatus(next)) {
          if (request === revision.current) setStatus(next);
          return next;
        }
        return null;
      } catch (error) {
        toast.error("File not cancelled", failureText(error));
        return null;
      }
    },
    [bridge],
  );

  const retry = useCallback(
    async (id: string): Promise<FromPcStatus | null> => {
      if (!bridge) return null;
      const request = ++revision.current;
      try {
        const next = await bridge.invoke<FromPcStatus>(BridgeMethods.fromPcRetry, { id });
        if (isFromPcStatus(next)) {
          if (request === revision.current) setStatus(next);
          return next;
        }
        return null;
      } catch (error) {
        toast.error("Try again did not work", failureText(error));
        return null;
      }
    },
    [bridge],
  );

  const show = useCallback(
    async (id?: string): Promise<boolean> => {
      if (!bridge) return false;
      try {
        await bridge.invoke(BridgeMethods.fromPcShow, id ? { id } : {});
        return true;
      } catch (error) {
        toast.error("Folder not opened", failureText(error));
        return false;
      }
    },
    [bridge],
  );

  return { status, cancel, retry, show };
}
