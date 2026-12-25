"use client";

import { useEffect, useRef, useState } from "react";
import { Link } from "react-router-dom";
import { Camera, Check, FolderOpen, Pause, Play } from "lucide-react";
import "../../styles/screens/recorder.css";
import { BridgeMethods, isNovaBridge } from "@/bridge/types";
import { failureText } from "@/lib/nova/failureText";
import { fmtClock } from "@/lib/nova/format";
import type { RecordingStatus } from "@/lib/nova/types";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { deviceName, shortcut, usePlatform } from "@/lib/nova/platform";
import { Btn, KeyCap } from "./ui";

/** 1.2 GB, 340 MB */
export function fmtBytes(bytes: number): string {
  if (bytes >= 1e9) return `${(bytes / 1e9).toFixed(1)} GB`;
  return `${bytes > 0 && bytes < 1e6 ? "under 1" : Math.round(bytes / 1e6)} MB`;
}

/** How long the free disk space lasts at this quality. */
export function fmtRoom(freeBytes: number, bitrateKbps: number): string {
  if (freeBytes <= 0 || bitrateKbps <= 0) return "—";
  const minutes = freeBytes / (bitrateKbps * 125) / 60;
  if (minutes < 1) return "under a minute";
  if (minutes < 60) return `${Math.floor(minutes)} min`;
  return `about ${Math.floor(minutes / 60)} h`;
}

const SOUND: Record<string, string> = { "system+mic": "Stream and your mic", system: "Stream", mic: "Your mic", none: "None" };

const fileName = (path: string) => path.split(/[\\/]/).pop() ?? path;

/** Recording and screenshots of the running stream. */
export function Recorder() {
  const n = useNova();
  const mac = usePlatform();
  const rec = n.recording;
  const state = rec?.state ?? "Idle";
  const active = state === "Recording" || state === "Paused";
  const saving = state === "Finalizing";
  const [busy, setBusy] = useState(false);
  const [shots, setShots] = useState(0);
  const [shotSaved, setShotSaved] = useState(false);
  const shotTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => () => clearTimeout(shotTimer.current ?? undefined), []);

  const run = async (failed: string, fn: () => Promise<void>) => {
    if (busy) return;
    setBusy(true);
    try {
      await fn();
    } catch (e) {
      toast.error(failed, failureText(e));
    } finally {
      setBusy(false);
    }
  };

  const start = () =>
    run("Recording not started", () =>
      nova.startRecording({
        fps: n.settings.recordFps,
        bitrateKbps: n.settings.recordBitrateKbps,
        hardware: n.settings.recordHardware,
        includeMic: n.settings.recordMic,
        includeSystemAudio: n.settings.recordSystemAudio,
        screenshotFormat: n.settings.screenshotFormat,
      }),
    );
  const stop = () => run("Recording not stopped", () => nova.stopRecording());
  const pauseOrResume = () =>
    state === "Paused"
      ? run("Recording not resumed", () => nova.resumeRecording())
      : run("Recording not paused", () => nova.pauseRecording());
  const screenshot = () =>
    run("Screenshot not saved", async () => {
      const path = await nova.takeScreenshot(n.settings.screenshotFormat);
      toast.ok("Screenshot saved", path ?? "It is in your Antcloud captures folder.");
      setShots((count) => count + 1);
      setShotSaved(true);
      clearTimeout(shotTimer.current ?? undefined);
      shotTimer.current = setTimeout(() => setShotSaved(false), 1800);
    });
  const showInFolder = () =>
    run("Folder not opened", async () => {
      const bridge = (window as unknown as { nova?: unknown }).nova;
      if (isNovaBridge(bridge)) await bridge.invoke(BridgeMethods.recordingShowInFolder);
    });

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // With Option the letters are the stream's own shortcuts.
      if (!e.shiftKey || e.altKey || !(e.ctrlKey || (mac && e.metaKey))) return;
      const target = e.target as HTMLElement | null;
      if (target && /^(INPUT|TEXTAREA|SELECT)$/.test(target.tagName)) return;
      const key = e.key.toLowerCase();
      // A key held down repeats, and would stop the recording it just started.
      if (e.repeat && "rps".includes(key)) return e.preventDefault();
      if (key === "r") {
        e.preventDefault();
        if (active) void stop();
        else if (!saving) void start();
      } else if (key === "p") {
        e.preventDefault();
        if (active) void pauseOrResume();
      } else if (key === "s") {
        e.preventDefault();
        void screenshot();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  return (
    <section className="rec" data-state={state} aria-label="Recording">
      {/* A new key replays the flash for every shot. */}
      {shots > 0 && <span key={shots} className="rec-flash" aria-hidden="true" />}

      <div className="rec-top">
        <div className="rec-status" aria-live="polite">
          <p className="rec-title">
            {active && <span className="rec-lamp" aria-hidden="true" />}
            {TITLE[state]}
          </p>
          {active || saving ? (
            <p className="rec-clock mono" aria-live="off">
              {fmtClock(Math.floor((rec?.elapsedMs ?? 0) / 1000))}
            </p>
          ) : state === "Error" && rec?.error ? (
            <p className="rec-problem">{rec.error}</p>
          ) : (
            <p className="rec-note">Saves the picture and sound as a video on {deviceName(mac)}.</p>
          )}
        </div>

        <div className="rec-buttons">
          <button type="button" className="rec-btn rec-btn-shot" onClick={() => void screenshot()} disabled={busy}>
            {shotSaved ? <Check size={18} strokeWidth={2} /> : <Camera size={18} strokeWidth={1.75} />}
            {shotSaved ? "Saved" : "Screenshot"}
          </button>
          {active && (
            <button type="button" className="rec-btn rec-btn-pause" onClick={() => void pauseOrResume()} disabled={busy}>
              {state === "Paused" ? <Play size={18} strokeWidth={1.75} /> : <Pause size={18} strokeWidth={1.75} />}
              {state === "Paused" ? "Resume" : "Pause"}
            </button>
          )}
          <button
            type="button"
            className="rec-btn rec-btn-main"
            onClick={() => void (active ? stop() : start())}
            disabled={busy || saving}
          >
            <span className="rec-core" aria-hidden="true" />
            {active ? "Stop recording" : saving ? "Saving" : "Start recording"}
          </button>
        </div>
      </div>

      {active && <div className="rec-tape" aria-hidden="true" />}
      {active && rec && <Stats rec={rec} mac={mac} />}

      {rec?.warning && state !== "Error" && <p className="rec-problem">{rec.warning}</p>}

      {state === "Idle" && rec?.filePath && (
        <div className="rec-saved">
          <Check size={16} strokeWidth={2} aria-hidden="true" />
          <p title={rec.filePath}>
            <b>{fileName(rec.filePath)}</b>
            <span>
              {[
                rec.elapsedMs >= 1000 && fmtClock(Math.floor(rec.elapsedMs / 1000)),
                (rec.fileBytes ?? 0) > 0 && fmtBytes(rec.fileBytes ?? 0),
              ]
                .filter(Boolean)
                .join(", ")}
            </span>
          </p>
          <Btn variant="quiet" className="btn-sm" onClick={() => void showInFolder()} disabled={busy}>
            <FolderOpen size={14} strokeWidth={1.75} />
            {mac ? "Show in Finder" : "Show in folder"}
          </Btn>
        </div>
      )}

      <p className="rec-keys">
        <span>
          <KeyCap>{shortcut("Ctrl+Shift+R", mac)}</KeyCap> {active ? "stop" : "record"}
        </span>
        {active && (
          <span>
            <KeyCap>{shortcut("Ctrl+Shift+P", mac)}</KeyCap> {state === "Paused" ? "resume" : "pause"}
          </span>
        )}
        <span>
          <KeyCap>{shortcut("Ctrl+Shift+S", mac)}</KeyCap> screenshot
        </span>
        <span className="rec-keys-note">in this window</span>
        <Link to="/settings?section=capture">Quality and sound</Link>
      </p>
    </section>
  );
}

const TITLE: Record<RecordingStatus["state"], string> = {
  Idle: "Record the stream",
  Recording: "Recording",
  Paused: "Paused",
  Finalizing: "Saving your video",
  Error: "Recording failed",
};

function Stats({ rec, mac }: { rec: RecordingStatus; mac: boolean }) {
  const items = [
    ["File size", (rec.fileBytes ?? 0) > 0 ? fmtBytes(rec.fileBytes ?? 0) : "—"],
    ["Picture", rec.width ? `${rec.width}×${rec.height}, ${rec.fps} fps` : `${rec.fps} fps`],
    ["Quality", rec.bitrateKbps > 0 ? `${(rec.bitrateKbps / 1000).toFixed(0)} Mbps, ${rec.hardware ? "GPU" : "CPU"}` : "—"],
    ["Sound", SOUND[rec.audio] ?? "—"],
    ["Room on your disk", fmtRoom(rec.diskFreeBytes, rec.bitrateKbps)],
    [`Load on ${deviceName(mac)}`, `${rec.processCpuPercent.toFixed(0)}% CPU`],
  ];
  return (
    <dl className="rec-stats">
      {items.map(([label, value]) => (
        <div key={label}>
          <dt>{label}</dt>
          <dd className="mono">{value}</dd>
        </div>
      ))}
    </dl>
  );
}
