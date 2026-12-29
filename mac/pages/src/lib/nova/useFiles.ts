"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  BridgeEvents,
  BridgeMethods,
  isNovaBridge,
  type FilesStatus,
  type NovaBridge,
} from "@/bridge/types";
import { failureText } from "./failureText";
import { toast } from "./useNova";

function findBridge(): NovaBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

function isFiles(value: unknown): value is FilesStatus {
  return (
    !!value &&
    typeof value === "object" &&
    Array.isArray((value as FilesStatus).items)
  );
}

/** Files dropped on the launcher or stream, or null while unknown. */
export function useFiles() {
  const [bridge] = useState(findBridge);
  const revision = useRef(0);
  const [status, setStatus] = useState<FilesStatus | null>(null);

  useEffect(() => {
    if (!bridge) return;
    let alive = true;
    const take = (value: unknown) => {
      if (alive && isFiles(value)) {
        revision.current++;
        setStatus(value);
      }
    };
    const off = bridge.on(BridgeEvents.filesChanged, take);
    const initial = revision.current;
    void bridge.invoke<FilesStatus>(BridgeMethods.filesList).then((value) => {
      if (revision.current === initial) take(value);
    }, () => {});
    return () => {
      alive = false;
      off();
    };
  }, [bridge]);

  const send = useCallback(
    async (paths: string[]): Promise<FilesStatus | null> => {
      if (!bridge) return null;
      const request = ++revision.current;
      try {
        const next = await bridge.invoke<FilesStatus>(BridgeMethods.filesSend, { paths });
        if (isFiles(next)) {
          if (request === revision.current) setStatus(next);
          return next;
        }
        return null;
      } catch (error) {
        toast.error("Files not sent", failureText(error));
        return null;
      }
    },
    [bridge],
  );

  const cancel = useCallback(
    async (id: string): Promise<FilesStatus | null> => {
      if (!bridge) return null;
      const request = ++revision.current;
      try {
        const next = await bridge.invoke<FilesStatus>(BridgeMethods.filesCancel, { id });
        if (isFiles(next)) {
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

  return { status, send, cancel };
}
