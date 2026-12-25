"use client";

import { useEffect, useRef, useState } from "react";
import { useInRouterContext, useNavigate } from "react-router-dom";
import { usePlatform } from "@/lib/nova/platform";
import { dismissToast, nova, pushToast, useNova, useToasts } from "@/lib/nova/useNova";
import { Btn, Dot } from "./ui";
import {
  knownVersion,
  readDismissedUpdate,
  rememberDismissedUpdate,
  updateNoticeKey,
} from "./updateManager";
import { Glass } from "./Glass";

/**
 * Global overlays, rendered inside the artboard so the composition stays whole:
 * maintenance + update banners, the full-maintenance notice, and toasts.
 *
 * Both maintenance surfaces are dismissible. The top banner collapses to a
 * compact chip; the full-region notice minimises to the same chip instead of
 * trapping the user behind a scrim. A region claim is not proof the service is
 * down — on 2026-12-05 the vendor flagged maintenance while only the realtime
 * socket was gone and every REST route still worked — so the notice explains
 * why it is there and lets the user carry on. The dismissal is remembered per
 * message, so a *new* notice still appears.
 */

type BannerMode = "open" | "min" | "closed";

const DISMISS_KEY = "nova.maintenance.dismissed";

function rememberDismissed(key: string) {
  try {
    localStorage.setItem(DISMISS_KEY, key);
  } catch {
    /* storage unavailable — dismissal lasts for this view only */
  }
}

function alreadyDismissed(key: string): boolean {
  try {
    return localStorage.getItem(DISMISS_KEY) === key;
  } catch {
    return false;
  }
}

/**
 * Identity of the current notice.
 *
 * Only the vendor's own message and start time belong here. An earlier version
 * also mixed in `snapshot.updatedAt`, which the host bumps on every snapshot —
 * so the key changed constantly, `alreadyDismissed` never matched, and the
 * banner reappeared on every refresh no matter how many times it was closed.
 * A new notice must re-open only when the *notice* is new.
 */
function noticeKey(message: string | null | undefined, start: string | null | undefined, kind: string) {
  return `${kind}::${start ?? ""}::${(message ?? "").slice(0, 120)}`;
}



function OpenUpdateDetails() {
  const navigate = useNavigate();
  return (
    <Btn
      variant="quiet"
      className="btn-sm"
      onClick={() => navigate("/settings", { state: { section: "updates" } })}
    >
      Details
    </Btn>
  );
}

export function Chrome() {
  const n = useNova();
  const mac = usePlatform();
  const inRouter = useInRouterContext();
  const toasts = useToasts();
  const warnedUpdateDone = useRef(false);
  const previousMaintenance = useRef(n.flags.maintenance);
  const [notifyOptIn, setNotifyOptIn] = useState(false);
  const [dismissedUpdate, setDismissedUpdate] = useState<string | null>(() => readDismissedUpdate());

  const maintenance = n.flags.maintenance;
  const update = n.flags.updateAvailable;
  const message = n.maintenanceMessage ?? undefined;
  // The notice's own identity — never the snapshot clock, which ticks constantly.
  const key = noticeKey(message, n.maintenanceStartTime, maintenance);

  const [modeOverride, setModeOverride] = useState<{ key: string; mode: BannerMode } | null>(null);
  // A different notice re-opens the banner unless it was already dismissed.
  const mode: BannerMode =
    maintenance === "none"
      ? "closed"
      : modeOverride?.key === key
        ? modeOverride.mode
        : alreadyDismissed(key)
          ? "closed"
          : "open";
  const setMode = (next: BannerMode) => setModeOverride({ key, mode: next });

  const dismiss = () => {
    setMode("closed");
    rememberDismissed(key);
  };

  useEffect(() => {
    const wasActive = previousMaintenance.current !== "none";
    previousMaintenance.current = maintenance;
    if (wasActive && maintenance === "none" && notifyOptIn) {
      pushToast({
        kind: "ok",
        title: "Maintenance is over",
        body: "You can start your PC again.",
      });
      setNotifyOptIn(false);
    }
  }, [maintenance, notifyOptIn]);

  useEffect(() => {
    if (n.client.version === n.client.latestVersion && !warnedUpdateDone.current) {
      warnedUpdateDone.current = true;
    }
  }, [n.client.version, n.client.latestVersion]);

  const bannerTitle =
    maintenance === "partial" ? "Partly in maintenance" : "Antcloud is in maintenance";
  const partialBody =
    message ??
    (n.demo
      ? "Fewer PCs are available in India, so starting may take longer."
      : "Fewer PCs may be available, so starting may take longer.");
  const fullBody =
    message ??
    "Antcloud says it is working on the India region, so your PC may not start right now. Keep this app open to see when it's over.";
  const updateTitle = n.demo
    ? `Antcloud ${n.client.latestVersion} is out`
    : "Update available";
  const latestVersion = knownVersion(n.client.latestVersion);
  const currentVersion = knownVersion(n.client.version);
  const updateKey = updateNoticeKey(n.demo ? "demo" : "host", latestVersion ?? currentVersion);
  const showUpdate = update && !n.client.updating && dismissedUpdate !== updateKey;
  const toggleNotify = () => setNotifyOptIn((v) => !v);
  const updateBody = n.demo
    ? `You have ${n.client.version}.`
    : latestVersion
      ? currentVersion
        ? `Antcloud released ${latestVersion}, you have ${currentVersion}. It has not been tested with your version of the app.`
        : `Antcloud released ${latestVersion}. It has not been tested with your version of the app.`
      : currentVersion
        ? `Antcloud released a new version, you have ${currentVersion}. It has not been tested with your version of the app.`
        : "Antcloud released a new version. It has not been tested with your version of the app.";

  return (
    <>
      {/* Collapsed chip — the minimised form of either surface. */}
      {maintenance !== "none" && mode === "min" && (
        <button type="button" className="banner-chip" onClick={() => setMode("open")}>
          <Dot tone="amber" breathe />
          <span>{bannerTitle}</span>
          <span className="banner-chip-x" aria-hidden="true">
            Show
          </span>
        </button>
      )}

      {maintenance === "partial" && mode === "open" && (
        <div className="banner" role="status">
          <Dot tone="amber" breathe />
          <span className="banner-title">{bannerTitle}</span>
          <span className="banner-body">{partialBody}</span>
          <div className="banner-actions">
            <Btn
              variant="ghost"
              className="btn-sm"
              aria-pressed={notifyOptIn}
              title={
                notifyOptIn
                  ? "You will be told when it is over. Click to turn this off."
                  : "Shows a message in this app when the maintenance is over"
              }
              onClick={toggleNotify}
            >
              {notifyOptIn ? "We'll tell you" : "Tell me when it's over"}
            </Btn>
            <Btn variant="ghost" className="btn-sm" onClick={() => setMode("min")} aria-label="Minimise">
              —
            </Btn>
            <Btn variant="ghost" className="btn-sm" onClick={dismiss} aria-label="Dismiss">
              ×
            </Btn>
          </div>
        </div>
      )}

      {showUpdate && (
        <div className="banner banner-update" role="status">
          <span className="banner-title">{updateTitle}</span>
          <span className="banner-body">{updateBody}</span>
          <div className="banner-actions">
            {!n.demo && inRouter && <OpenUpdateDetails />}
            {/* Antcloud's own update page only has a Windows installer. */}
            {(n.demo || !mac) && (
              <Btn
                variant="quiet"
                className="btn-sm"
                onClick={() => (n.demo ? nova.runUpdate() : nova.openUpdate())}
              >
                {n.demo ? "Update" : "Open update page"}
              </Btn>
            )}
            <Btn
              variant="ghost"
              className="btn-sm"
              aria-label="Dismiss"
              onClick={() => {
                setDismissedUpdate(updateKey);
                if (n.demo) nova.setFlag({ updateAvailable: false });
                else rememberDismissedUpdate(updateKey);
              }}
            >
              ×
            </Btn>
          </div>
        </div>
      )}

      {n.client.updating && n.client.updateProgress != null && (
        <div className="banner banner-update" role="status">
          <span className="banner-title">Updating Antcloud</span>
          <span className="banner-body">
            {n.client.updateProgress}%. The app restarts itself when it is done.
          </span>
        </div>
      )}

      {/* Full-region notice. Dismissible like the one the official client shows. */}
      {maintenance === "full" && mode === "open" && (
        <div className="scrim" role="alertdialog" aria-label="Maintenance in progress">
          <Glass className="modal" shape={{ bezel: 14, thickness: 22 }}>
            <h2 className="scr-h">Antcloud is in maintenance</h2>
            <p className="scr-sub">{fullBody}</p>
            <p className="scr-sub" style={{ marginTop: 10, opacity: 0.7, fontSize: 12 }}>
              This notice comes from Antcloud and can be wrong. You can close it and try anyway.
            </p>
            <div style={{ display: "flex", gap: 10, marginTop: 22 }}>
              <Btn
                variant="primary"
                aria-pressed={notifyOptIn}
                title={
                  notifyOptIn
                    ? "You will be told when it is over. Click to turn this off."
                    : "Shows a message in this app when the maintenance is over"
                }
                onClick={toggleNotify}
              >
                {notifyOptIn ? "We'll tell you" : "Tell me when it's over"}
              </Btn>
              <Btn variant="quiet" onClick={() => setMode("min")}>
                Keep it small
              </Btn>
              <Btn variant="ghost" onClick={dismiss}>
                Close
              </Btn>
            </div>
          </Glass>
        </div>
      )}

      <div className="toasts" aria-live="polite">
        {toasts.map((t) => (
          <div key={t.id} className={`toast toast-${t.kind}`} data-leaving={t.leaving || undefined}>
            <Dot
              tone={t.kind === "error" ? "danger" : t.kind === "warn" ? "amber" : t.kind === "ok" ? "mint" : "quiet"}
              breathe={t.kind === "warn"}
            />
            <div>
              <p className="toast-title">{t.title}</p>
              {t.body && <p className="toast-body">{t.body}</p>}
              {t.action && (
                <button
                  type="button"
                  className="btn btn-ghost btn-sm"
                  style={{ marginTop: 6 }}
                  onClick={() => {
                    t.action?.run();
                    dismissToast(t.id);
                  }}
                >
                  {t.action.label}
                </button>
              )}
            </div>
            <button type="button" className="toast-x" aria-label="Dismiss" onClick={() => dismissToast(t.id)}>
              ×
            </button>
          </div>
        ))}
      </div>
    </>
  );
}