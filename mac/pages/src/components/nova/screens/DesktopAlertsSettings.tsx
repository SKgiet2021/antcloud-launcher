"use client";

import { useState, useSyncExternalStore } from "react";
import { useNova, toast } from "@/lib/nova/useNova";
import { usePlatform } from "@/lib/nova/platform";
import { Btn } from "../ui";
import {
  desktopNotificationBridgeAvailable,
  saveDesktopAlertPreferences,
  sendDesktopNotification,
  useDesktopAlertPreferences,
  type DesktopAlertEventKind,
} from "../desktopAlerts";
import "../../../styles/screens/desktop-alerts.css";

const EVENT_ROWS: Array<{
  key: DesktopAlertEventKind;
  label: string;
  note: string;
}> = [
  { key: "ready", label: "PC ready", note: "Your PC has started, or it could not start." },
  { key: "low", label: "Plan low", note: "10 minutes or less left on your plan." },
  { key: "lost", label: "Stream lost", note: "The stream dropped or the PC turned off, and it wasn't you." },
  { key: "done", label: "Recording saved", note: "The file is finished." },
];

const subscribeToBridge = () => () => {};
const serverBridgeUnavailable = () => false;

function Switch({
  checked,
  disabled,
  label,
  onChange,
}: {
  checked: boolean;
  disabled: boolean;
  label: string;
  onChange: (value: boolean) => void;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      aria-label={label}
      className="sw da-sw"
      data-on={checked || undefined}
      disabled={disabled}
      onClick={() => onChange(!checked)}
    >
      <span className="sw-knob" />
    </button>
  );
}

/** Opt-in desktop alerts, part of the settings page. */
export function DesktopAlertsSettings() {
  const n = useNova();
  const mac = usePlatform();
  const alertsName = mac ? "Mac notifications" : "Windows alerts";
  const settingsName = mac ? "System Settings" : "Windows settings";
  const systemName = mac ? "macOS" : "Windows";
  const preferences = useDesktopAlertPreferences();
  const [testing, setTesting] = useState(false);
  const [testStatus, setTestStatus] = useState<string | null>(null);
  const [testTone, setTestTone] = useState<"neutral" | "ok" | "error">("neutral");
  const neutralStatus = mac
    ? "Shows a sample, so you can check that macOS lets them through."
    : "Shows a sample, so you can check that Windows lets them through.";
  const statusText = testStatus ?? neutralStatus;

  const demo = n.demo === true;
  const bridgeAvailable = useSyncExternalStore(
    subscribeToBridge,
    desktopNotificationBridgeAvailable,
    serverBridgeUnavailable,
  );
  const controlsLocked = demo || !bridgeAvailable;

  function persist(next: typeof preferences) {
    if (!saveDesktopAlertPreferences(next)) {
      toast.error(
        "Alert setting not saved",
        "Nothing was changed. Try again.",
      );
    }
  }

  async function runTest() {
    if (demo || testing) return;
    setTesting(true);
    setTestStatus("Sending…");
    setTestTone("neutral");
    const result = await sendDesktopNotification("test", { demo });
    setTesting(false);
    if (result.ok) {
      setTestTone("ok");
      const sentStatus = mac
        ? `Sent. If you didn't see it, check that notifications are allowed in ${settingsName}.`
        : `Sent. If you didn't see it, check Focus Assist and notifications in ${settingsName}.`;
      const sentToast = mac
        ? `If you didn't see it, check that notifications are allowed in ${settingsName}.`
        : `If you didn't see it, check Focus Assist and notifications in ${settingsName}.`;
      setTestStatus(sentStatus);
      toast.ok("Test alert sent", sentToast);
      return;
    }
    const unsupported = result.reason === "unsupported";
    setTestTone("error");
    setTestStatus(
      unsupported
        ? `Not sent. This version of the app can't show ${alertsName}.`
        : `Not sent. ${systemName} did not accept it.`,
    );
    toast.error(
      "Test alert not sent",
      unsupported
        ? `This version of the app can't show ${alertsName}.`
        : `${systemName} did not accept it.`,
    );
  }

  return (
    <section className="da-settings" aria-labelledby="desktop-alerts-title">
      <h2 id="desktop-alerts-title" className="sr-only">
        {alertsName}
      </h2>

      <div className="da-list">
        <div className="da-row">
          <div className="da-row-txt">
            <b>Show {alertsName}</b>
            <span>
              {demo
                ? `The demo never shows ${alertsName}.`
                : !bridgeAvailable
                  ? "Only the desktop app can do this."
                  : "For when you are doing something else while your PC starts or streams."}
            </span>
          </div>
          <Switch
            checked={preferences.enabled}
            disabled={controlsLocked}
            label={`Show ${alertsName}`}
            onChange={(enabled) => persist({ ...preferences, enabled })}
          />
        </div>

        {EVENT_ROWS.map((row) => (
          <div className="da-row" key={row.key} data-muted={!preferences.enabled || undefined}>
            <div className="da-row-txt">
              <b>{row.label}</b>
              <span>{row.note}</span>
            </div>
            <Switch
              checked={preferences.events[row.key]}
              disabled={controlsLocked}
              label={`${row.label} alert`}
              onChange={(checked) =>
                persist({
                  ...preferences,
                  events: { ...preferences.events, [row.key]: checked },
                })
              }
            />
          </div>
        ))}
      </div>

      <div className="da-test">
        <div className="da-test-copy">
          <b>Try it</b>
          <span className="da-status" data-tone={testTone === "neutral" ? undefined : testTone} aria-live="polite">
            {statusText}
          </span>
        </div>
        <Btn
          variant="ghost"
          className="btn-sm"
          disabled={demo || !bridgeAvailable || testing}
          onClick={() => void runTest()}
        >
          {testing ? "Sending…" : "Send a test alert"}
        </Btn>
      </div>
    </section>
  );
}