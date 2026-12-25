"use client";

import { useState } from "react";
import { useNavigate, useParams } from "react-router-dom";
import "../../../styles/screens/flow.css";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { VegaFigure } from "../VegaFigure";
import { ScreenShell, Btn } from "../ui";
import { errorDef, type ErrorAction } from "@/lib/nova/errors";
import { dismissErrorToIdle, goStart, requestStop } from "@/lib/nova/sessionActions";
import { deviceName, usePlatform } from "@/lib/nova/platform";
import type { ErrorReason } from "@/lib/nova/types";

/** Where the shared text promises something only the demo can do. */
const HOST_BODIES: Partial<Record<ErrorReason, string>> = {
  serversfull: "All PCs in India are taken right now. Check again in a little while.",
  maintenanceFull: "The India region is being worked on, so PCs can't start right now. Contact support for the current status.",
  compatibility: "Your cloud PC uses a newer version of the stream than this app. Download the installer to look for a version that fits.",
  vpnMissing: "The secure tunnel to your cloud PC isn't running. Open Tailscale on this PC, check that it says connected, then try again.",
};

/** The usual texts of these say that the PC was not started. */
const WHILE_ON_BODIES: Partial<Record<ErrorReason, string>> = {
  serversfull: "All PCs in India are taken right now. Check again in a little while.",
  vmissue: "Try again.",
  vmnotfound: "Try again.",
  serverProblem: "Antcloud's server has a problem. Wait a minute, then try again.",
};

/** The Mac app has no installer to download. */
const MAC_BODIES: Partial<Record<ErrorReason, string>> = {
  compatibility: "Your cloud PC now uses a newer version of the stream, so this app has to be updated before it can connect.",
};

/** Errors — one screen per reason, each with a way forward. */
export function ErrorScreen() {
  const nav = useNavigate();
  const params = useParams();
  const n = useNova();
  const mac = usePlatform();
  const reason = (params.reason ?? n.snapshot.error ?? "unknown") as ErrorReason;
  // The page stays until the PC answers. A second press must not ask twice.
  const [busy, setBusy] = useState(false);
  const retry = (go: () => unknown) => {
    if (busy) return;
    setBusy(true);
    void dismissErrorToIdle().then(go).finally(() => setBusy(false));
  };
  const def = errorDef(reason, mac);
  const mayStillBeOn = n.snapshot.mayStillBeOn === true;
  // There is no tunnel setting in this app, so the host build does not offer one.
  const baseActions = def.actions.filter((action) => n.demo || action.act !== "vpn").map((action) => {
    if (n.demo) return action;
    if (action.act === "install" || action.act === "takeover" || action.act === "notify") {
      return { ...action, label: "Contact support", act: "support" as const };
    }
    if (action.act === "update") {
      return { ...action, label: "Download installer", act: "update" as const };
    }
    return action;
  });
  const actions = mayStillBeOn && !baseActions.some((action) => action.act === "stop")
    ? [
        ...baseActions.filter((action) => action.kind !== "quiet"),
        { label: "Stop PC", kind: "warn" as const, act: "stop" as const },
        ...baseActions.filter((action) => action.kind === "quiet"),
      ]
    : baseActions;
  const hostBody = (mac && MAC_BODIES[reason]) || HOST_BODIES[reason];
  const plainBody = n.demo
    ? def.body
    : hostBody
      ? mac
        ? hostBody.replace("this PC", deviceName(true))
        : hostBody
      : def.body;
  const body = mayStillBeOn
    ? `${WHILE_ON_BODIES[reason] ?? plainBody} Your PC may still be on.`
    : plainBody;
  const hasLogsAction = actions.some((action) => action.act === "logs");

  const run = (act: ErrorAction) => {
    switch (act) {
      case "retry-start":
        retry(() => goStart(nav));
        break;
      case "retry-connect":
        retry(() => nova.connect(n.settings));
        break;
      case "stop":
        void requestStop();
        break;
      case "back":
        nova.clearError();
        nav("/");
        break;
      case "login":
        void nova.logout().finally(() => nav("/login", { replace: true }));
        break;
      case "settings":
        nav("/stream-settings");
        break;
      case "plans":
        // The host opens the real store; the demo keeps the current plan.
        void nova.openPlans();
        if (n.demo) toast.info("Plans", "The plan picker lives in the real store — this demo keeps your current plan.");
        nav("/");
        break;
      case "queue":
        nova.setFlag({ queueNextBoot: true });
        retry(() => goStart(nav));
        break;
      case "update":
        if (n.demo) {
          nova.runUpdate();
          toast.ok("Updating Antcloud", "The client restarts itself when the download finishes.");
        } else {
          // Antcloud's own update page only has a Windows installer.
          if (mac) nav("/settings", { state: { section: "updates" } });
          else void nova.openUpdate();
        }
        break;
      case "install":
        if (n.demo) {
          toast.ok("Reinstalling the guest agent", "It takes about twenty seconds on the next start.");
          nova.clearError();
          void nova.start({ settings: n.settings, keepAlive: false });
        } else {
          void nova.openSupport();
        }
        break;
      case "support":
        void nova.openSupport();
        break;
      case "takeover":
        if (n.demo) {
          toast.ok("Session taken over", "The other device was disconnected.");
          nova.clearError();
          void nova.connect(n.settings);
        } else {
          void nova.openSupport();
        }
        break;
      case "notify":
        if (n.demo) {
          toast.ok("We'll ping you", "The moment the region is back, Antcloud lets you know.");
          nav("/");
        } else {
          void nova.openSupport();
        }
        break;
      case "vpn":
        nav("/settings");
        break;
      case "logs":
        nav("/logs");
        break;
    }
  };

  return (
    <ScreenShell footer={false}>
      <div className="flow-center err-center">
        <div className="err-col nova-rise">
          <h1 className="err-title">{def.title}</h1>
          <p className="err-body">{body}</p>
          {n.demo && <p className="err-detail">{def.detail}</p>}
          <div className="err-actions">
            {actions.map((a) => (
              <Btn
                key={a.act}
                variant={a.kind === "primary" ? "primary" : a.kind === "warn" ? "warn" : "quiet"}
                className="btn-lg"
                disabled={busy && a.act.startsWith("retry")}
                onClick={() => run(a.act)}
              >
                {a.label}
              </Btn>
            ))}
            {!hasLogsAction && (
              <Btn variant="ghost" className="btn-lg" onClick={() => nav("/logs")}>
                Open logs
              </Btn>
            )}
          </div>
          <p className="err-ref">
            If you contact support, give them this code: <span className="mono">{def.code}</span>
          </p>
        </div>
        <VegaFigure className="err-vega" mood={reason === "serversfull" ? "working" : "alert"} />
      </div>
    </ScreenShell>
  );
}
