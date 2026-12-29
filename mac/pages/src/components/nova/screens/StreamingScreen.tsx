"use client";

import { failureText } from "@/lib/nova/failureText";
import { useCallback, useEffect, useRef, useState } from "react";
import "../../../styles/screens/console.css";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { ScreenShell, Btn, Sparkline, Dot, KeyCap } from "../ui";
import { TimeOdometer } from "../Odometer";
import { MicSwitch } from "../MicSwitch";
import { Recorder } from "../Recorder";
import { DownloadGuard } from "../DownloadGuard";
import { FileTray } from "../FileTray";
import { StreamShortcuts } from "../Shortcuts";
import { SecondDisplayPilot } from "../SecondDisplayPilot";
import { codecLabel, fmtBitrate, fmtClock, fmtDur, resetText } from "@/lib/nova/format";
import type { StreamSettings, StreamStatus } from "@/lib/nova/types";
import { deviceName, shortcut, usePlatform } from "@/lib/nova/platform";
import { requestStop } from "@/lib/nova/sessionActions";

const CONN = ["Good", "Poor"] as const;

/** Normal sessions sit around 60 to 95 ms, so only more than this is worth a warning. */
const HIGH_DELAY_MS = 100;

/** A measured number, rounded for reading; a dash when there is no measurement. */
const num = (v: number | null | undefined, digits = 0) =>
  v != null && Number.isFinite(v) ? v.toFixed(digits) : "—";

/** Streaming — live session control. Numbers roll, the sparkline breathes. */
export function StreamingScreen() {
  const n = useNova();
  const mac = usePlatform();
  const device = deviceName(mac);
  const [clip, setClip] = useState("");
  const [statsOn, setStatsOn] = useState(true);
  const [fallbackDismissed, setFallbackDismissed] = useState(false);
  const [fallbackApplied, setFallbackApplied] = useState(false);
  const [qualityBusy, setQualityBusy] = useState(false);
  const s = n.stream;
  const q = n.quality;
  const lowFuel = n.remaining < n.reserveMinutes;
  const presetPending = useRef(false);

  const answerQuality = useCallback(
    async (accept: boolean) => {
      if (!nova.lowerQuality || qualityBusy) return;
      setQualityBusy(true);
      try {
        const state = await nova.lowerQuality(accept);
        if (accept) {
          if (state?.lowered) {
            toast.ok("Picture quality lowered", "The stream window opens again in a few seconds.");
          } else {
            toast.error("The picture was not lowered", "The stream is unchanged.");
          }
        }
      } catch (error) {
        if (accept) toast.error("The picture was not lowered", failureText(error, "The stream is unchanged."));
      } finally {
        setQualityBusy(false);
      }
    },
    [qualityBusy],
  );

  const applyBalanced = useCallback(async (): Promise<boolean> => {
    if (presetPending.current) return false;
    presetPending.current = true;
    try {
      const applied = await (nova.applyPreset("Balanced") as unknown);
      if (applied === false) {
        toast.error("Balanced was not applied", "Your settings are unchanged.");
        return false;
      }
      return true;
    } catch (error) {
      toast.error(
        "Balanced was not applied",
        failureText(error, "Your settings are unchanged."),
      );
      return false;
    } finally {
      presetPending.current = false;
    }
  }, []);

  // Ctrl+F5 (bound globally) lands here as an event — the metrics fold away.
  useEffect(() => {
    const h = () => setStatsOn((v) => !v);
    window.addEventListener("nova-toggle-stats", h);
    return () => window.removeEventListener("nova-toggle-stats", h);
  }, []);

  const loss = s?.networkDropPercent ?? 0;
  const overkill = n.settings.fps > 60 || n.settings.bitrateKbps > 20000;


  const br = fmtBitrate(s?.bitrateKbps ?? null);

  const [hiding, setHiding] = useState(false);
  const hide = async () => {
    if (hiding) return;
    setHiding(true);
    try {
      const hidden = await nova.hideStream();
      if (!hidden) toast.error("Stream not hidden", "It is still open. Try again.");
    } catch (error) {
      toast.error(
        "Stream not hidden",
        failureText(error, "It is still open. Try again."),
      );
    } finally {
      setHiding(false);
    }
  };

  const stage = () => {
    const cmd = nova.createClipboardPasteCommand(clip || undefined);
    if (!cmd.text) {
      toast.info("Nothing to send", "Type or paste some text first.");
      return;
    }
    // clipboard.paste is a host action; the host's answer is the truth.
    void nova.pasteToVm(cmd.text).then((r) => {
      if (r.ok) {
        toast.ok(
          "Sent to the PC",
          n.demo
            ? `Press ${shortcut(cmd.hotkey, mac)} in the stream to paste it.`
            : "The text was sent to the stream window. Click where you want to type first.",
        );
      } else {
        toast.error("Text not sent", r.message ?? "Try again.");
      }
    });
  };

  const copyIp = () => {
    const ip = n.vmIp;
    if (!ip) {
      toast.info("No address yet", "Your PC has not reported its address.");
      return;
    }
    const clipboard = typeof navigator !== "undefined" ? navigator.clipboard : undefined;
    if (!clipboard || typeof clipboard.writeText !== "function") {
      toast.error("IP not copied", "Clipboard access is not available.");
      return;
    }
    void clipboard.writeText(ip).then(
      () => toast.ok("IP copied", `${ip} is on your clipboard.`),
      () => toast.error("IP not copied", "The clipboard write failed."),
    );
  };

  const delay = s?.pingMs ?? s?.latencyMs ?? null;
  const slow = (delay ?? 0) > HIGH_DELAY_MS;

  return (
    <ScreenShell>
      <h1 className="sr-only">Streaming</h1>
      <div className="stream-grid nova-scroll">
        <section className="stream-left nova-rise" aria-label="Session">
          <p className="stream-clock">{fmtClock(n.sessionSec)}</p>
          <p className="lab stream-clock-label">Streaming</p>

          <div className={`mini-fuel ${lowFuel ? "mini-fuel-low" : ""}`}>
            <div className="mini-fuel-num">
              <b>
                <TimeOdometer minutes={Math.ceil(n.remaining - 1e-6)} />
              </b>
              <span className="lab">plan time left</span>
            </div>
            <div className="mini-fuel-bar" role="img" aria-label={`${fmtDur(n.remaining)} of your plan left`}>
              <div className="mini-fuel-fill" style={{ width: `${(n.remaining / n.totalMinutes) * 100}%` }} />
            </div>
            <p className="lab" style={{ marginTop: 8 }}>
              {resetText(n.resetAt, "Resets ")}
            </p>
          </div>

          <div className="stream-actions">
            <Btn variant="primary" className="btn-lg" disabled={hiding} onClick={() => void hide()}>
              Hide stream, keep PC on
            </Btn>
            <Btn variant="warn" className="btn-lg" onClick={() => void requestStop()}>
              Stop PC
            </Btn>
            <p className="lab stream-stop-key">
              or press <KeyCap>{shortcut("Ctrl+Shift+X", mac)}</KeyCap> {mac ? "" : "twice "}in this window
            </p>
          </div>

          <MicSwitch />
          <DownloadGuard />
          <SecondDisplayPilot enabled />

          {loss >= 2 && overkill && n.settings.autoFallback && !fallbackDismissed && (
            <div className="banner banner-update stream-offer" role="status">
              <span className="banner-title">Losing {loss.toFixed(1)}% of the data</span>
              <span className="banner-body">
                {fallbackApplied
                  ? "Balanced is selected. Reconnect to use it."
                  : "Your connection can't keep up with these settings. Balanced may look smoother."}
              </span>
              <Btn
                variant="quiet"
                className="btn-sm"
                onClick={() => {
                  void applyBalanced().then((applied) => {
                    if (!applied) return;
                    setFallbackApplied(true);
                    toast.info("Balanced selected", "Reconnect to use it.");
                  });
                }}
              >
                Use Balanced
              </Btn>
              <Btn variant="ghost" className="btn-sm" onClick={() => setFallbackDismissed(true)}>
                Keep current
              </Btn>
            </div>
          )}

          {q?.offer && (
            <div className="banner banner-update stream-offer" role="status">
              <span className="banner-title">The connection is weak</span>
              <span className="banner-body">
                {q.recording
                  ? "Lowering the picture stops the recording. Stop recording to lower it."
                  : "Lower the picture quality for this stream? The stream window closes and opens again."}
              </span>
              {!q.recording && (
                <Btn
                  variant="quiet"
                  className="btn-sm"
                  disabled={qualityBusy}
                  onClick={() => void answerQuality(true)}
                >
                  Lower the picture quality
                </Btn>
              )}
              <Btn
                variant="ghost"
                className="btn-sm"
                disabled={qualityBusy}
                onClick={() => void answerQuality(false)}
              >
                Keep it as it is
              </Btn>
            </div>
          )}
        </section>

        <section className="stream-right nova-rise-late" aria-label="Stream">
          {statsOn ? (
            <div>
              <LagHints status={s} settings={n.settings} recordingCpu={n.recording?.processCpuPercent ?? 0} mac={mac} />
              <div className="metrics">
                <Metric label="Delay" value={num(delay)} unit="ms" hot={slow} />
                <Metric
                  label="Picture"
                  value={s?.videoWidth && s.videoHeight ? `${s.videoWidth}×${s.videoHeight}` : "—"}
                  sub={s?.videoFps != null ? `${num(s.videoFps)} fps` : undefined}
                />
                <Metric label="Data rate" value={br.split(" ")[0]} unit={br.split(" ")[1]} />
                <Metric label="Lost data" value={num(s?.networkDropPercent, 1)} unit="%" hot={loss > 2} />
                <Metric
                  label="Late frames"
                  value={num(s?.jitterDropPercent, 1)}
                  unit="%"
                  hot={(s?.jitterDropPercent ?? 0) > 1}
                />
                <Metric
                  label="Time to show a frame"
                  value={num(s?.decodeTimeMs, 1)}
                  unit="ms"
                  hot={(s?.decodeTimeMs ?? 0) > 12}
                />
              </div>
              <div className="spark-row">
                <HistorySpark
                  title="Delay, last 2 minutes"
                  note={`amber above ${HIGH_DELAY_MS} ms`}
                  values={n.latencyHistory}
                  warnAbove={HIGH_DELAY_MS}
                />
                <HistorySpark
                  title="Data rate, last 2 minutes"
                  note={
                    q?.lowered && q.bitrateKbps != null
                      ? `using ${fmtBitrate(q.bitrateKbps)} for this stream`
                      : `set to ${fmtBitrate(n.settings.bitrateKbps)}`
                  }
                  values={n.bitrateHistory}
                />
              </div>
            </div>
          ) : (
            <p className="lab">
              The numbers are hidden. Press <KeyCap>{shortcut("Ctrl+F5", mac)}</KeyCap> to show them.
            </p>
          )}

          {!n.demo && <Recorder />}
          <FileTray />

          <div>
            <p className="stream-sec-title">Send text to your PC</p>
            <div className="clip-input-row">
              <input
                className="inp"
                placeholder="Type or paste text"
                value={clip}
                onChange={(e) => setClip(e.target.value)}
                aria-label="Text to send to your PC"
              />
              <Btn variant="quiet" onClick={stage}>
                Send
              </Btn>
            </div>
            <p className="lab" style={{ marginTop: 10 }}>
              <KeyCap>{shortcut(n.clipboardHotkey, mac)}</KeyCap> in the stream pastes what you last copied on {device}.
            </p>
          </div>

          <details className="fold">
            <summary>All numbers</summary>
            <div className="mission-metrics">
              <MissionStat label="Ping" value={`${num(s?.pingMs)} ms`} />
              <MissionStat label="Stream delay" value={`${num(s?.latencyMs)} ms, ±${num(s?.latencyVarianceMs)}`} />
              <MissionStat label="Network" value={s?.networkKbps != null ? `${num(s.networkKbps / 1000, 1)} Mbps` : "—"} />
              <MissionStat label="Frames arriving" value={`${num(s?.incomingFps)} fps`} />
              <MissionStat label="Frames decoded" value={`${num(s?.decodingFps)} fps`} />
              <MissionStat
                label="Link"
                value={
                  s?.connectionStatus != null
                    ? (CONN[s.connectionStatus] ?? "—")
                    : s?.firstVideoPacket
                      ? "Good"
                      : "Waiting for video"
                }
              />
              <MissionStat label="Sound" value={s?.audioChannels != null ? `${s.audioChannels} channels` : "—"} />
              <MissionStat label="Format" value={`${codecLabel(n.settings.codec)}, ${n.settings.decoder} decoder`} />
              <MissionStat label="Colour" value={`${n.settings.hdr ? "HDR" : "SDR"}, ${n.settings.yuv444 ? "4:4:4" : "4:2:0"}`} />
              <MissionStat label="Frame pacing" value={n.settings.framePacing ? "On" : "Off"} />
              <MissionStat label="Kept on while hidden" value={fmtDur(n.heldSec / 60)} />
              <MissionStat label="PC" value={n.machine.name} />
              <MissionStat label="Region" value={n.machine.region} />
              <MissionStat label="Stream window" value={n.client.version} />
              <div className="mission-stat">
                <span className="lab">Address</span>
                <span className="stream-ip">
                  <b className="mono">{n.vmIp ?? "—"}</b>
                  <Btn variant="ghost" className="btn-sm" onClick={copyIp}>
                    Copy address
                  </Btn>
                </span>
              </div>
            </div>
          </details>

          <details className="fold">
            <summary>Keyboard shortcuts</summary>
            <div>
              <StreamShortcuts />
            </div>
          </details>
        </section>
      </div>
    </ScreenShell>
  );
}

function LagHints({
  status,
  settings,
  recordingCpu,
  mac,
}: {
  status: StreamStatus | null;
  settings: StreamSettings;
  recordingCpu: number;
  mac: boolean;
}) {
  const device = deviceName(mac);
  const Device = device.charAt(0).toUpperCase() + device.slice(1);
  const hints: string[] = [];
  if (!status) {
    hints.push("Waiting for the first numbers from the stream.");
  } else {
    if (!status.firstVideoPacket) hints.push("No picture has arrived yet.");
    if ((status.pingMs ?? status.latencyMs ?? 0) > HIGH_DELAY_MS) hints.push("The delay is high. A lower quality setting may help.");
    if ((status.latencyVarianceMs ?? 0) > 12) hints.push("The connection is uneven, most likely Wi-Fi or a busy network.");
    if (status.incomingFps != null && status.decodingFps != null && status.decodingFps < status.incomingFps * 0.95) {
      hints.push(`${Device} can't decode every frame. Try hardware decoding or fewer fps.`);
    }
    /* A still picture needs little data, so a low rate alone means nothing. */
    if (
      status.bitrateKbps != null &&
      status.bitrateKbps < settings.bitrateKbps * 0.75 &&
      (status.networkDropPercent ?? 0) > 1
    ) {
      hints.push("Your network is holding the picture quality back.");
    }
  }
  if (recordingCpu > 60) {
    const encoder = mac ? "Use the video hardware" : "Use the graphics card";
    hints.push(`Recording is using a lot of ${device}. Turn on "${encoder}" or lower its fps.`);
  }
  const good = hints.length === 0;

  return (
    <div className="lag-hints" data-good={good || undefined}>
      {good ? (
        <p>The stream is running well.</p>
      ) : (
        hints.map((h) => <p key={h}>{h}</p>)
      )}
    </div>
  );
}

function HistorySpark({
  title,
  note,
  values,
  warnAbove,
}: {
  title: string;
  note: string;
  values: number[];
  warnAbove?: number;
}) {
  const waiting = values.length < 2;
  return (
    <div className="spark-card">
      <p className="spark-title">
        {title} <span className="lab">{note}</span>
      </p>
      <Sparkline values={waiting ? [] : values} warnAbove={warnAbove} width={360} height={56} />
      {waiting && <p className="lab">Waiting for data</p>}
    </div>
  );
}

function MissionStat({ label, value }: { label: string; value: string }) {
  return (
    <div className="mission-stat">
      <span className="lab">{label}</span>
      <b className="mono">{value}</b>
    </div>
  );
}

function Metric({
  label,
  value,
  unit,
  sub,
  hot = false,
}: {
  label: string;
  value: string | number;
  unit?: string;
  sub?: string;
  hot?: boolean;
}) {
  return (
    <div className={`metric ${hot ? "hot" : ""}`}>
      <span className="lab">{label}</span>
      <b>
        {value}
        {unit && <small>{unit}</small>}
      </b>
      {sub && <span className="lab">{sub}</span>}
    </div>
  );
}
