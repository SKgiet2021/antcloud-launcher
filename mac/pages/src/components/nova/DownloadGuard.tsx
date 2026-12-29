"use client";

import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { useDownloads } from "@/lib/nova/useDownloads";
import { useDesktopAlertPreferences } from "./desktopAlerts";
import { whileShown } from "@/lib/nova/onScreen";
import {
  DOWNLOAD_GUARD_NOTE,
  DOWNLOAD_GUARD_TITLE,
  downloadGuardText,
  NOTIFICATIONS_OFF_NOTE,
} from "./downloadsCopy";
import "../../styles/screens/downloads.css";

/** The per-session switch that turns the PC off after Steam and Epic downloads. */
export function DownloadGuard({ className }: { className?: string }) {
  const { status, set, cancel } = useDownloads();
  const alerts = useDesktopAlertPreferences();
  const [busy, setBusy] = useState(false);
  const [now, setNow] = useState(() => Date.now());

  useEffect(() => {
    if (!status || (status.phase !== "ask" && status.phase !== "turningOff")) return;
    if (!status.turnOffAt) return;
    return whileShown(() => setNow(Date.now()), 1000);
  }, [status]);

  if (!status) return null;
  const armed = status.armed;
  const notificationsOn = alerts.enabled;
  const line = downloadGuardText(status, now);

  const choose = async (on: boolean) => {
    if (busy) return;
    setBusy(true);
    try {
      await set(on);
    } finally {
      setBusy(false);
    }
  };

  const keep = async () => {
    if (busy) return;
    setBusy(true);
    try {
      await cancel();
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={`dl-guard ${className ?? ""}`} aria-label={DOWNLOAD_GUARD_TITLE}>
      <div className="dl-head">
        <div className="dl-copy">
          <b className="dl-title">{DOWNLOAD_GUARD_TITLE}</b>
          <span className="dl-note">{DOWNLOAD_GUARD_NOTE}</span>
          {!notificationsOn && (
            <span className="dl-block">
              {NOTIFICATIONS_OFF_NOTE}{" "}
              <Link to="/settings" state={{ section: "app" }}>
                Alerts and motion
              </Link>
            </span>
          )}
        </div>
        <button
          type="button"
          role="switch"
          aria-checked={armed}
          aria-label={DOWNLOAD_GUARD_TITLE}
          aria-busy={busy || undefined}
          disabled={busy || !notificationsOn}
          className="sw"
          data-on={armed || undefined}
          onClick={() => void choose(!armed)}
        >
          <span className="sw-knob" />
        </button>
      </div>
      {line && (
        <div className="dl-line" role="status" aria-live="polite">
          <span role={line.countdown ? "timer" : undefined}>{line.text}</span>
          {line.helperOld && (
            <>
              {" "}
              <Link to="/settings" state={{ section: "helper" }}>
                PC helper settings
              </Link>
            </>
          )}
          {status.phase === "ask" && (
            <button
              type="button"
              className="dl-keep"
              disabled={busy}
              onClick={() => void keep()}
            >
              Keep it on
            </button>
          )}
        </div>
      )}
    </section>
  );
}
