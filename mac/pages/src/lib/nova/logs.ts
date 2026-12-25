import type { NovaState } from "./mockController";
import { fmtClock, fmtFull, fmtInt } from "./format";
import { isMac, shortcut } from "./platform";

export type LogLevel = "info" | "warn" | "error";

export interface LogLine {
  t: Date;
  level: LogLevel;
  msg: string;
}

const line = (t: Date, level: LogLevel, msg: string): LogLine => ({ t, level, msg });

/** Session log — the machine conversation for the current/last session. */
export function sessionLogs(n: NovaState): LogLine[] {
  const now = n.now;
  const s = n.snapshot.state;
  const out: LogLine[] = [
    line(new Date(now.getTime() - 600_000), "info", `control · authenticated plan=${n.plan?.planName ?? "—"}`),
    line(new Date(now.getTime() - 540_000), "info", `region · india healthy rtt=${n.machine.rttMs}ms`),
  ];
  if (s === "Starting" || s === "Booting" || n.bootStep > 0) {
    out.push(
      line(new Date(now.getTime() - 300_000), "info", "host · reservation requested"),
      line(new Date(now.getTime() - 240_000), "info", "host · reserved name=nova-fra-0447"),
      line(new Date(now.getTime() - 180_000), "info", "disk · attaching vol-7f3a snapshot=latest"),
      line(new Date(now.getTime() - 120_000), "info", "guest · windows boot progress 100%"),
      line(new Date(now.getTime() - 60_000), "info", "agent · stream agent ready v1.5"),
    );
  }
  if (n.queuePosition != null) {
    out.push(line(now, "warn", `capacity · queued position=${n.queuePosition}`));
  }
  if (n.vmIp) {
    out.push(line(now, "info", `pairing · vm=${n.vmIp} pinned=true`));
  }
  if (s === "Streaming") {
    out.push(
      line(now, "info", `stream · first video packet after 84ms codec=${n.settings.codec}`),
      line(now, "info", `stream · video=${n.stream?.videoWidth}x${n.stream?.videoHeight}@${n.stream?.videoFps} in=${n.stream?.incomingFps}fps dec=${n.stream?.decodingFps}fps`),
      line(now, "info", `stream · latency=${n.stream?.latencyMs}ms ±${n.stream?.latencyVarianceMs} bitrate=${fmtInt((n.stream?.bitrateKbps ?? 0) / 1000)}mbps`),
    );
    if ((n.stream?.latencyMs ?? 0) > 27) {
      out.push(line(now, "warn", `stream · latency spike ${n.stream?.latencyMs}ms — jitter buffer widened`));
    }
  }
  if (s === "KeepAlive") {
    out.push(
      line(now, "info", `keepalive · holding vm=${n.vmIp} idle=${fmtClock(n.idleSec)}`),
      line(now, "info", `metering · burn continues while held (${fmtInt(Math.ceil(n.remaining))} min left)`),
    );
  }
  if (s === "Cooldown") {
    out.push(line(now, "info", `teardown · host released, disk preserved, cooldown=${Math.ceil(n.cooldownSecLeft ?? 0)}s`));
  }
  if (s === "Error" && n.snapshot.error) {
    out.push(line(now, "error", `error · reason=${n.snapshot.error} — see diagnostics`));
  }
  if (s === "Idle") {
    out.push(line(now, "info", "host · released"));
  }
  return out.reverse();
}

/** Client log — this launcher's own chatter. */
export function clientLogs(n: NovaState, mac = isMac()): LogLine[] {
  const now = n.now;
  return [
    line(now, "info", `client · nova ${n.client.version} sha=${n.client.hash}`),
    line(now, "info", `settings · preset=${n.settings.preset} ${n.settings.resolution}@${n.settings.fps} ${n.settings.codec}`),
    line(now, "info", `decoder · ${n.settings.decoder} hdr=${n.settings.hdr} yuv444=${n.settings.yuv444}`),
    line(now, "info", `tunnel · nova-tunnel up (udp 47998–48000)`),
    line(now, "info", `hotkeys · paste=${shortcut(n.clipboardHotkey, mac)} stats=${shortcut("Ctrl+F5", mac)} mouse=${shortcut("Ctrl+F8", mac)}`),
    line(now, "warn", "client · frame pacing enabled — vsync disabled by preset"),
    line(now, "info", `clipboard · mode=pc→vm text-only`),
  ].reverse();
}

/** Diagnostics — doctor output + environment facts. */
export function doctorOutput(n: NovaState): string {
  return [
    `$ nova doctor`,
    `client      ${n.client.version} (${n.client.path})`,
    `hash        ${n.client.hash}`,
    `os          windows 11 23h2 · webview2 128`,
    `decoder     ${n.settings.decoder} · hevc ✓ av1 ✓ hdr ✓`,
    `tunnel      nova-tunnel connected · udp 47998–48000 open`,
    `network     ${n.machine.region} rtt ${n.machine.rttMs}ms · loss 0.0%`,
    `plan        ${n.plan?.planName ?? "—"} · ${fmtInt(n.plan?.leftMinutes ?? 0)} min left`,
    `guest agent v1.5 detected on vol-7f3a`,
    `verdict     all checks passed`,
  ].join("\n");
}

export function diagnosticsLogs(n: NovaState): LogLine[] {
  const now = n.now;
  return [
    line(now, "info", "net · mtu 1500 · qos off"),
    line(now, "info", `net · rtt p50=${n.machine.rttMs}ms p95=${n.machine.rttMs + 9}ms`),
    line(now, "info", "gpu · driver 546.01 · d3d11 feature level 12_1"),
    line(now, "info", "display · 2560x1440@165hz hdr=off"),
    line(now, "warn", "power · usb selective suspend enabled — may pause gamepad"),
    line(now, "info", "disk · 412 gb free on c:\\"),
    line(now, "info", `client · path=${n.client.path}`),
    line(now, "info", `client · sha=${n.client.hash}`),
  ].reverse();
}

const SECRET = /(eyJ[\w-]{8,}|token[=:]\s*\S+|authorization[=:]\s*\S+|pin\s*=\s*\S+)/gi;

/** Redact tokens/pins before rendering. Returns the safe text and a count. */
export function redact(text: string): { text: string; count: number } {
  let count = 0;
  const out = text.replace(SECRET, () => {
    count++;
    return "••••redacted••••";
  });
  return { text: out, count };
}
