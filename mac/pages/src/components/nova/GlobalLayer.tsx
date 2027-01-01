"use client";

import { useEffect, useRef, useState } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { X } from "lucide-react";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { requestStop } from "@/lib/nova/sessionActions";
import { bindConnectivity, useConnectivity } from "@/lib/nova/connectivity";
import { Dot } from "./ui";
import { Glass } from "./Glass";
import { AppShortcuts, StreamShortcuts } from "./Shortcuts";
import { VEGA_EVENT } from "./Vega";
import {
  alertSwitch,
  desktopAlertKindsBetween,
  sendDesktopNotification,
  useDesktopAlertPreferences,
  type DesktopAlertSignals,
} from "./desktopAlerts";
import type { CaptureSystemKeys } from "@/lib/nova/types";
import { askMacApp, deviceName, inMacApp, shortcut, usePlatform } from "@/lib/nova/platform";
import "../../styles/screens/flow.css";


const UTILITY_ROUTES = ["/games", "/history", "/speedtest", "/logs", "/legal", "/settings", "/stream-settings", "/controller", "/dev/states"];

const CAPTURE_CYCLE: CaptureSystemKeys[] = ["Never", "Fullscreen", "Always"];

/**
 * GlobalLayer — the launcher's keyboard + network senses.
 *
 * Every hotkey the UI prints is actually bound here, state-gated so nothing
 * hijacks typing or the settings' own capture. F1 opens the cheatsheet
 * anywhere; a real network drop raises the offline banner and a toast when
 * it returns.
 */
export function GlobalLayer() {
  const n = useNova();
  const nav = useNavigate();
  const loc = useLocation();
  const online = useConnectivity();
  const mac = usePlatform();
  const device = deviceName(mac);
  const Device = device.charAt(0).toUpperCase() + device.slice(1);
  const panicKeys = shortcut("Ctrl+Shift+X", mac);
  const alertsName = mac ? "Mac notifications" : "Windows alerts";
  const systemName = mac ? "macOS" : "Windows";
  const settingsName = mac ? "System Settings" : "Windows settings";
  const [sheet, setSheet] = useState(false);
  const state = n.snapshot.state;
  const streamFailure = n.snapshot.streamFailure ?? null;
  const dialogRef = useRef<HTMLDivElement | null>(null);
  const closeRef = useRef<HTMLButtonElement | null>(null);
  const restoreFocus = useRef<HTMLElement | null>(null);
  const desktopAlerts = useDesktopAlertPreferences();
  const alertSignalsRef = useRef<DesktopAlertSignals | null>(null);
  // The plan itself only changes between sessions; this one counts down while you play.
  const leftMinutes = n.plan ? Math.ceil(n.remaining - 1e-6) : null;
  const recordingState = n.recording?.state ?? null;
  const recordingFilePath = n.recording?.filePath ?? null;
  const recordingError = n.recording?.error ?? null;

  // Browser online/offline events — bound once.
  useEffect(() => bindConnectivity(), []);

  // Reduce motion is a global preference — apply it as soon as the app loads.
  useEffect(() => {
    const id = "nova-reduce-motion";
    document.getElementById(id)?.remove();
    if (!n.settings.reduceMotion) return;
    const style = document.createElement("style");
    style.id = id;
    style.textContent =
      "*,*::before,*::after{animation-duration:0.01ms!important;animation-iteration-count:1!important;transition-duration:0.01ms!important;scroll-behavior:auto!important;}";
    document.head.appendChild(style);
    return () => {
      style.remove();
    };
  }, [n.settings.reduceMotion]);

  // Network transitions → honest toasts.
  const wasOnline = useRef(online);
  // Timestamp of the first Ctrl+Shift+X press, for the two-press confirm.
  const panicArmed = useRef(0);
  useEffect(() => {
    // Going offline has its own banner, which stays until the network is back.
    if (!wasOnline.current && online)
      toast.ok(
        "Back online",
        "If your stream dropped, connect again.",
      );
    wasOnline.current = online;
  }, [online]);

  // Opt-in desktop alerts fire only on authoritative post-hydration edges.
  useEffect(() => {
    if (!n.hydrated) {
      alertSignalsRef.current = null;
      return;
    }
    const next: DesktopAlertSignals = {
      state,
      streamFailure,
      leftMinutes,
      recordingState,
      recordingFilePath,
      recordingError,
    };
    const previous = alertSignalsRef.current;
    alertSignalsRef.current = next;
    if (!previous || n.demo || !desktopAlerts.enabled) return;

    for (const kind of desktopAlertKindsBetween(previous, next)) {
      if (!desktopAlerts.events[alertSwitch(kind)]) continue;
      void sendDesktopNotification(kind, { demo: n.demo }).then((result) => {
        if (result.ok || result.reason === "demo") return;
        toast.error(
          mac ? "Mac notification not shown" : "Windows alert not shown",
          result.reason === "unsupported"
            ? `This version of the app can't show ${alertsName}.`
            : `Check that notifications are allowed in ${settingsName}.`,
        );
      });
    }
  }, [
    n.hydrated,
    n.demo,
    state,
    streamFailure,
    leftMinutes,
    recordingState,
    recordingFilePath,
    recordingError,
    desktopAlerts,
    mac,
    alertsName,
    settingsName,
  ]);

  // Keyboard shortcuts dialog: initial focus, bounded Tab cycling, restore focus.
  useEffect(() => {
    if (!sheet) return;
    restoreFocus.current =
      document.activeElement instanceof HTMLElement ? document.activeElement : null;
    closeRef.current?.focus();

    const trap = (e: KeyboardEvent) => {
      if (e.key !== "Tab") return;
      const dialog = dialogRef.current;
      if (!dialog) return;
      const focusables = [...dialog.querySelectorAll<HTMLElement>(
        'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])',
      )].filter((el) => el.tabIndex >= 0);
      if (focusables.length === 0) {
        e.preventDefault();
        dialog.focus();
        return;
      }
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      const active = document.activeElement;
      const inside = active instanceof Node && dialog.contains(active);
      if (e.shiftKey) {
        if (!inside || active === first) {
          e.preventDefault();
          last.focus();
        }
      } else if (!inside || active === last) {
        e.preventDefault();
        first.focus();
      }
    };
    document.addEventListener("keydown", trap);
    return () => {
      document.removeEventListener("keydown", trap);
      const target = restoreFocus.current;
      restoreFocus.current = null;
      if (target?.isConnected) target.focus();
    };
  }, [sheet]);

  useEffect(() => {
    const show = () => setSheet(true);
    window.addEventListener("nova-show-shortcuts", show);
    return () => window.removeEventListener("nova-show-shortcuts", show);
  }, []);

  useEffect(() => {
    const h = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null;
      const typing =
        !!t &&
        (t.tagName === "INPUT" ||
          t.tagName === "TEXTAREA" ||
          t.tagName === "SELECT" ||
          t.isContentEditable);

      // F1 (⌘/ on the Mac) — cheatsheet, anywhere (except while typing).
      if (e.key === "F1" || (mac && e.metaKey && e.key === "/")) {
        e.preventDefault();
        setSheet((v) => !v);
        return;
      }
      if ((e.metaKey || (!mac && e.ctrlKey)) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === "k") {
        e.preventDefault();
        window.dispatchEvent(new Event(VEGA_EVENT));
        return;
      }
      if (e.key === "Escape") {
        if (sheet) {
          setSheet(false);
          return;
        }
        // An open dialog closes itself on Escape; the page behind it stays.
        if (document.querySelector('[aria-modal="true"]')) return;
        if (!typing && UTILITY_ROUTES.some((p) => loc.pathname.startsWith(p))) {
          nav(state === "LoggedOut" && loc.pathname.startsWith("/legal") ? "/login" : "/");
          return;
        }
      }

      if (typing) return;

      // Ctrl+Shift+X — panic. Works wherever a machine exists to stop.
      // A single stray shortcut must never be able to shut a running VM down
      // and burn a cooldown: it takes two presses, on the Mac an answer.
      const launcherModifier = e.ctrlKey || (mac && e.metaKey);
      if (launcherModifier && e.shiftKey && !e.altKey && (e.key === "X" || e.key === "x")) {
        e.preventDefault();
        if (e.repeat) return;
        if (
          state !== "Streaming" &&
          state !== "Starting" &&
          state !== "Booting" &&
          state !== "Ready" &&
          state !== "Connecting" &&
          state !== "KeepAlive"
        ) {
          panicArmed.current = 0;
          return;
        }
        if (mac) {
          void requestStop({ ask: true });
          return;
        }
        const armed = panicArmed.current && Date.now() - panicArmed.current < 2500;
        if (!armed) {
          panicArmed.current = Date.now();
          toast.warn(
            `Press ${panicKeys} again`,
            "The second press stops your PC.",
          );
          return;
        }
        panicArmed.current = 0;
        void requestStop();
        return;
      }

      // Enter — launch straight from the ready gate.
      if (state === "Ready" && e.key === "Enter" && t === document.body) {
        e.preventDefault();
        void nova.connect(n.settings);
        return;
      }

      // The client hotkeys only mean something while a stream is open.
      if (state !== "Streaming") return;

      // The same keys as in the stream. With Option held only `code` names the letter.
      const letter = mac && e.ctrlKey && e.altKey && e.shiftKey ? e.code : null;
      if ((e.key === "F5" && e.ctrlKey) || letter === "KeyS") {
        e.preventDefault(); // keep the browser from hard-reloading
        window.dispatchEvent(new CustomEvent("nova-toggle-stats"));
        return;
      }
      if (letter === "KeyM") {
        e.preventDefault();
        window.dispatchEvent(new CustomEvent("nova-native-command", { detail: "microphone" }));
        return;
      }
      if (!mac && e.key === "F8" && e.ctrlKey) {
        e.preventDefault();
        const next = !n.settings.showPerformanceOverlay;
        void Promise.resolve(nova.setSettings({ showPerformanceOverlay: next }))
          .then((ok) => {
            if (ok === true) {
              toast.info(
                next ? "Performance overlay on" : "Performance overlay off",
                "It takes effect the next time you connect.",
              );
            } else {
              toast.error("Performance overlay not saved", "Try again.");
            }
          })
          .catch(() => {
            toast.error("Performance overlay not saved", "Try again.");
          });
        return;
      }
      if (!mac && e.key === "F9" && !e.ctrlKey && !e.altKey && !e.metaKey) {
        e.preventDefault();
        const i = CAPTURE_CYCLE.indexOf(n.settings.captureSystemKeys);
        const next = CAPTURE_CYCLE[(i + 1) % CAPTURE_CYCLE.length];
        void Promise.resolve(nova.setSettings({ captureSystemKeys: next }))
          .then((ok) => {
            if (ok === true) {
              toast.info(
                `${mac ? "Keys like ⌘Tab" : "Windows keys"} go to the stream: ${next.toLowerCase()}`,
                "It takes effect the next time you connect.",
              );
            } else {
              toast.error("Input capture not saved", "Try again.");
            }
          })
          .catch(() => {
            toast.error("Input capture not saved", "Try again.");
          });
        return;
      }
      if (e.key === "F10" && !e.ctrlKey && !e.altKey && !e.metaKey) {
        e.preventDefault();
        if (inMacApp()) {
          askMacApp("app.toggleFullScreen");
          return;
        }
        void (async () => {
          try {
            if (document.fullscreenElement) {
              await document.exitFullscreen();
              toast.info("Back to windowed", "Press F10 for full screen.");
            } else {
              await document.documentElement.requestFullscreen();
              toast.info("Fullscreen", "Press F10 again to leave.");
            }
          } catch {
            toast.error("Fullscreen not changed", `${systemName} did not allow it.`);
          }
        })();
      }
    };
    window.addEventListener("keydown", h);
    return () => window.removeEventListener("keydown", h);
  }, [state, n.settings, sheet, loc.pathname, nav, mac, panicKeys, systemName]);

  return (
    <>
      {!online && (
        <div className="banner banner-offline" role="status">
          <Dot tone="amber" breathe />
          <span className="banner-title">You&apos;re offline</span>
          <span className="banner-body">
            {Device} lost its network. An open stream may drop, and you will have to connect again
            yourself.
          </span>
        </div>
      )}

      {sheet && (
        <div
          ref={dialogRef}
          className="scrim"
          role="dialog"
          aria-modal="true"
          aria-label="Keyboard shortcuts"
          tabIndex={-1}
          onClick={(e) => {
            if (e.target === e.currentTarget) setSheet(false);
          }}
        >
          <Glass className="modal modal-hk" shape={{ bezel: 14, thickness: 22 }}>
            <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
              <h2 className="scr-h">Keyboard shortcuts</h2>
              <button
                ref={closeRef}
                type="button"
                className="toast-x"
                aria-label="Close shortcuts"
                onClick={() => setSheet(false)}
              >
                <X size={14} strokeWidth={2} />
              </button>
            </div>
            <div className="hk-cols">
              <StreamShortcuts />
              <AppShortcuts />
            </div>
          </Glass>
        </div>
      )}
    </>
  );
}
