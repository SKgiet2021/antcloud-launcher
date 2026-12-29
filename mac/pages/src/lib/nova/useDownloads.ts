"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  BridgeEvents,
  BridgeMethods,
  isNovaBridge,
  type DownloadsStatus,
  type NovaBridge,
} from "@/bridge/types";
import { failureText } from "./failureText";
import { toast } from "./useNova";

function findBridge(): NovaBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

function isDownloads(value: unknown): value is DownloadsStatus {
  return (
    !!value &&
    typeof value === "object" &&
    typeof (value as DownloadsStatus).armed === "boolean" &&
    typeof (value as DownloadsStatus).phase === "string"
  );
}

/** The turn-off guard for this session, or null while unknown. */
export function useDownloads() {
  const [bridge] = useState(findBridge);
  const revision = useRef(0);
  const [status, setStatus] = useState<DownloadsStatus | null>(null);

  useEffect(() => {
    if (!bridge) return;
    let alive = true;
    const take = (value: unknown) => {
      if (alive && isDownloads(value)) {
        revision.current++;
        setStatus(value);
      }
    };
    const off = bridge.on(BridgeEvents.downloadsChanged, take);
    const initial = revision.current;
    void bridge.invoke<DownloadsStatus>(BridgeMethods.downloadsGet).then((value) => {
      if (revision.current === initial) take(value);
    }, () => {});
    return () => {
      alive = false;
      off();
    };
  }, [bridge]);

  const set = useCallback(
    async (on: boolean): Promise<DownloadsStatus | null> => {
      if (!bridge) return null;
      const request = ++revision.current;
      try {
        const next = await bridge.invoke<DownloadsStatus>(BridgeMethods.downloadsSet, { on });
        if (isDownloads(next)) {
          if (request === revision.current) setStatus(next);
          return next;
        }
        return null;
      } catch (error) {
        toast.error(on ? "Turn off not set" : "Switch not changed", failureText(error));
        return null;
      }
    },
    [bridge],
  );

  const cancel = useCallback(async (): Promise<DownloadsStatus | null> => {
    if (!bridge) return null;
    const request = ++revision.current;
    try {
      const next = await bridge.invoke<DownloadsStatus>(BridgeMethods.downloadsCancel, {});
      if (isDownloads(next)) {
        if (request === revision.current) {
          setStatus(next);
          if (!next.armed) toast.ok("Your PC stays on", "It won't turn off by itself for downloads.");
        }
        return next;
      }
      return null;
    } catch (error) {
      toast.error("Could not keep your PC on", failureText(error));
      return null;
    }
  }, [bridge]);

  return { status, set, cancel };
}
