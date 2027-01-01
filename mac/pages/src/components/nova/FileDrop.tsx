"use client";

import { useEffect, useState } from "react";
import { useLocation } from "react-router-dom";
import { usePlatform } from "@/lib/nova/platform";
import { useFiles } from "@/lib/nova/useFiles";
import { useLinkStatus } from "@/lib/nova/useLinkStatus";
import { toast, useNova } from "@/lib/nova/useNova";
import "../../styles/screens/files.css";
import { fileErrorText } from "./filesCopy";

/** These pages list the files themselves. */
const SHOWS_FILES = ["/", "/streaming", "/keepalive"];

/** Takes files dropped anywhere on the window, whatever page is open. */
export function FileDrop() {
  const { pathname } = useLocation();
  const { state } = useNova().snapshot;
  const mac = usePlatform();
  const connected = useLinkStatus(mac)?.state === "connected";
  const { send } = useFiles();
  const [over, setOver] = useState(false);

  useEffect(() => {
    const onDrag = (event: Event) => {
      setOver(Boolean((event as CustomEvent<{ active?: boolean }>).detail?.active));
    };
    const onDrop = (event: Event) => {
      setOver(false);
      const raw = (event as CustomEvent<{ paths?: unknown }>).detail?.paths;
      const paths = Array.isArray(raw)
        ? raw.filter((path): path is string => typeof path === "string" && path.trim().length > 0)
        : [];
      if (paths.length === 0) return;
      if (!connected) {
        const live =
          state === "Ready" ||
          state === "Connecting" ||
          state === "Streaming" ||
          state === "KeepAlive";
        toast.info(
          "Not sent",
          live
            ? "Start your stream first. The PC helper connects about 30 seconds after it starts."
            : "Your PC is off. Start it and its stream first.",
        );
        return;
      }
      void send(paths).then((status) => {
        if (!status) return;
        if (status.items.some((item) => item.state === "queued" || item.state === "sending")) {
          if (!SHOWS_FILES.includes(pathname)) {
            toast.info("Sending to your PC", "Home shows how far it is.");
          }
          return;
        }
        const failed = status.items.find((item) => item.state === "failed");
        if (failed) toast.info("Not sent", fileErrorText(failed.error));
      });
    };
    window.addEventListener("nova-files-drag", onDrag);
    window.addEventListener("nova-files-dropped", onDrop);
    return () => {
      window.removeEventListener("nova-files-drag", onDrag);
      window.removeEventListener("nova-files-dropped", onDrop);
    };
  }, [connected, state, send, pathname]);

  if (!over || !connected) return null;
  return (
    <div className="files-drop" role="status" aria-live="polite">
      <b>Send to your PC</b>
      <span>It goes to Downloads\From Mac on your PC.</span>
    </div>
  );
}
