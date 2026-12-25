"use client";

import { failureText } from "@/lib/nova/failureText";
import { useEffect, useState } from "react";
import { BridgeEvents, BridgeMethods, isNovaBridge, type MicStatus, type NovaBridge } from "@/bridge/types";
import { toast } from "@/lib/nova/useNova";
import { MIC_HOTKEY } from "@/lib/nova/types";
import { isMac, shortcut, usePlatform } from "@/lib/nova/platform";
import { Btn, KeyCap, Toggle } from "./ui";

const MIC_ERROR: Record<string, { text: string; macText: string; button?: string; macButton?: string }> = {
  noMic: {
    text: "No microphone was found on this PC.",
    macText: "No microphone was found on this Mac.",
    button: "Open sound settings",
  },
  blocked: {
    text: "Windows does not let apps use your microphone.",
    macText: "macOS does not let apps use your microphone.",
    button: "Open Windows settings",
    macButton: "Open System Settings",
  },
  busy: { text: "Another app is keeping your microphone to itself.", macText: "Another app is keeping your microphone to itself." },
  failed: {
    text: "Your microphone does not work right now.",
    macText: "Your microphone does not work right now.",
    button: "Open sound settings",
  },
};

function errorEntry(status: MicStatus) {
  return MIC_ERROR[status.error ?? ""] ?? MIC_ERROR.failed;
}

/** One plain sentence about the microphone, the same on every page. */
export function micText(status: MicStatus, mac = isMac()): string {
  if (status.state === "error") {
    const entry = errorEntry(status);
    return mac ? entry.macText : entry.text;
  }
  if (status.state === "live") {
    const name = status.device || "your microphone";
    return status.hearing ? `Sending your voice from ${name}.` : `On, using ${name}.`;
  }
  return status.on
    ? "Your cloud PC hears you as soon as the stream is open."
    : "Your cloud PC can't hear you.";
}

/** Live microphone state, or null while unknown and in builds without it. */
export function useMic() {
  const [bridge] = useState<NovaBridge | null>(() => {
    if (typeof window === "undefined") return null;
    const candidate = (window as unknown as { nova?: unknown }).nova;
    return isNovaBridge(candidate) ? candidate : null;
  });
  const [status, setStatus] = useState<MicStatus | null>(null);

  useEffect(() => {
    if (!bridge) return;
    let alive = true;
    const take = (value: unknown) => {
      if (alive && typeof (value as MicStatus | null)?.state === "string") setStatus(value as MicStatus);
    };
    const off = bridge.on(BridgeEvents.micChanged, take);
    // A build without the feature simply hides the switch.
    void bridge.invoke(BridgeMethods.micStatus).then(take, () => {});
    return () => {
      alive = false;
      off();
    };
  }, [bridge]);

  const set = async (on: boolean): Promise<MicStatus | null> => {
    try {
      const next = await bridge?.invoke<MicStatus>(BridgeMethods.micSet, { on });
      if (typeof next?.state !== "string") return null;
      setStatus(next);
      return next;
    } catch (error) {
      toast.error("Microphone not switched", failureText(error));
      return null;
    }
  };
  const openSettings = () => void bridge?.invoke(BridgeMethods.micOpenSettings).catch(() => {});

  return { status, set, openSettings };
}

export function MicFix({ status, onClick, mac: macProp }: { status: MicStatus; onClick: () => void; mac?: boolean }) {
  const hookMac = usePlatform();
  const mac = macProp ?? hookMac;
  const entry = errorEntry(status);
  const button = status.state === "error" ? (mac ? entry.macButton ?? entry.button : entry.button) : undefined;
  return button ? (
    <Btn variant="quiet" className="btn-sm" onClick={onClick}>
      {button}
    </Btn>
  ) : null;
}

/** The microphone switch beside the running stream. */
export function MicSwitch() {
  const mac = usePlatform();
  const { status, set, openSettings } = useMic();
  if (!status) return null;
  return (
    <div className="mic-switch" data-state={status.state} data-hearing={status.hearing || undefined}>
      <div className="mic-switch-row">
        <Toggle checked={status.on} onChange={(on) => void set(on)} label="Microphone" />
        <span className="mic-switch-title">Microphone</span>
        <KeyCap>{shortcut(MIC_HOTKEY, mac)}</KeyCap>
      </div>
      <p className="mic-switch-note">{micText(status, mac)}</p>
      <MicFix status={status} onClick={openSettings} mac={mac} />
    </div>
  );
}
