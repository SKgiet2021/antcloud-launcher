"use client";

import { useState, type ReactNode } from "react";
import { Link } from "react-router-dom";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { videoDims } from "@/lib/nova/mockController";
import { MIC_HOTKEY, MOUSE_MODE_HOTKEY } from "@/lib/nova/types";
import { deviceName, shortcut, usePlatform } from "@/lib/nova/platform";
import { MicFix, micText, useMic } from "../MicSwitch";
import { ScreenShell, Btn, Toggle } from "../ui";
import { codecLabel, fmtMbps, presetLabel, resolutionLabel } from "@/lib/nova/format";
import { cn } from "@/lib/utils";
import type {
  CaptureSystemKeys,
  StreamAspect,
  StreamAudio,
  StreamCodec,
  StreamDecoder,
  StreamPreset,
  StreamResolution,
  StreamSettings,
} from "@/lib/nova/types";
import "../../../styles/screens/stream-settings.css";

/* ————————————————————————————— options ——————————————————————————————— */

const PRESET_LIST: readonly StreamPreset[] = [
  "Custom",
  "LowLatency",
  "Balanced",
  "Quality",
  "FourKHdr",
  "Competitive",
];

async function applyPresetWithFeedback(preset: StreamPreset): Promise<void> {
  try {
    const outcome: unknown = await Promise.resolve(nova.applyPreset(preset));
    if (outcome === false) {
      toast.error("Preset not applied", `${presetLabel(preset)} could not be applied. Try again.`);
    }
  } catch {
    toast.error("Preset not applied", `${presetLabel(preset)} could not be applied. Try again.`);
  }
}

const RESOLUTIONS: readonly StreamResolution[] = [
  "P360",
  "P720",
  "P1080",
  "P1440",
  "P2160",
  "Custom",
];

const ASPECTS: readonly StreamAspect[] = ["R16x9", "R16x10", "R21x9"];
const ASPECT_LABEL: Record<StreamAspect, string> = {
  R16x9: "16:9",
  R16x10: "16:10",
  R21x9: "21:9",
};

const FPS_VALUES: readonly number[] = [30, 60, 90, 120, 144, 240];

const CODECS: readonly StreamCodec[] = ["Auto", "H264", "Hevc", "Av1"];
const DECODERS: readonly StreamDecoder[] = ["Auto", "Software", "Hardware"];

const AUDIOS: readonly StreamAudio[] = ["Stereo", "Surround51", "Surround71"];
const AUDIO_LABEL: Record<StreamAudio, string> = {
  Stereo: "Stereo",
  Surround51: "5.1",
  Surround71: "7.1",
};

const KEY_CAPTURE: readonly CaptureSystemKeys[] = ["Never", "Fullscreen", "Always"];

const KEY_CAPTURE_LABEL: Record<CaptureSystemKeys, string> = {
  Never: "This PC",
  Fullscreen: "Cloud PC in full screen",
  Always: "Cloud PC",
};

/* ————————————————————————————— pieces ————————————————————————————————— */

/** Segmented control with display labels and per-option disable — for the
 *  choices the shared Seg cannot render (numeric fps, 5.1/7.1, aspect). */
function Pick<T extends string>({
  options,
  value,
  onChange,
  ariaLabel,
}: {
  options: readonly { v: T; lab: string; dis?: boolean }[];
  value: T;
  onChange: (v: T) => void;
  ariaLabel: string;
}) {
  return (
    <div className="seg" role="radiogroup" aria-label={ariaLabel}>
      {options.map((o) => (
        <button
          key={o.v}
          type="button"
          role="radio"
          aria-checked={o.v === value}
          aria-disabled={o.dis || undefined}
          data-dis={o.dis || undefined}
          className={cn("seg-opt", o.v === value && "seg-on")}
          onClick={() => {
            if (!o.dis) onChange(o.v);
          }}
        >
          {o.lab}
        </button>
      ))}
    </div>
  );
}

/** One hairline row: label + note on the left, control on the right. */
function Row({ lab, note, children }: { lab: string; note?: ReactNode; children: ReactNode }) {
  return (
    <div className="set-row">
      <div className="set-labwrap">
        <p className="set-lab">{lab}</p>
        {note != null && <p className="set-note">{note}</p>}
      </div>
      <div className="set-ctl">{children}</div>
    </div>
  );
}

/** Toggle row; wraps the shared Toggle and greys it out when disabled. */
function SwitchRow({
  lab,
  note,
  checked,
  disabled = false,
  onChange,
  label,
}: {
  lab: string;
  note?: ReactNode;
  checked: boolean;
  disabled?: boolean;
  onChange: (v: boolean) => void;
  label: string;
}) {
  return (
    <div className="set-row">
      <div className="set-labwrap">
        <p className="set-lab">{lab}</p>
        {note != null && <p className="set-note">{note}</p>}
      </div>
      <span className="set-sw" data-dis={disabled || undefined}>
        <Toggle
          checked={checked}
          disabled={disabled}
          onChange={(v) => {
            if (!disabled) onChange(v);
          }}
          label={label}
        />
      </span>
    </div>
  );
}

/** Mono number input that commits on blur/Enter, clamped to [min, max]. */
function NumField({
  value,
  min,
  max,
  allowZero = false,
  onCommit,
  ariaLabel,
}: {
  value: number;
  min: number;
  max: number;
  allowZero?: boolean;
  onCommit: (v: number) => void;
  ariaLabel: string;
}) {
  const [draft, setDraft] = useState<string | null>(null);
  const shown = draft ?? String(value);
  const commit = () => {
    const parsed = Number.parseInt(shown, 10);
    setDraft(null);
    if (Number.isNaN(parsed)) return;
    if (allowZero && parsed === 0) {
      if (value !== 0) onCommit(0);
      return;
    }
    const clamped = Math.min(max, Math.max(min, parsed));
    if (clamped !== value) onCommit(clamped);
  };
  return (
    <input
      type="number"
      className="inp inp-mono set-num"
      value={shown}
      min={min}
      max={max}
      step={1}
      aria-label={ariaLabel}
      onChange={(e) => setDraft(e.target.value)}
      onBlur={commit}
      onKeyDown={(e) => {
        if (e.key === "Enter") e.currentTarget.blur();
      }}
    />
  );
}

/* ————————————————————————————— screen ————————————————————————————————— */

/** Stream settings — the whole stream contract on one hairline grid. */
export function StreamSettingsScreen() {
  const n = useNova();
  const mac = usePlatform();
  const s = n.settings;
  const mic = useMic();
  const device = deviceName(mac);
  const Device = device.charAt(0).toUpperCase() + device.slice(1);
  const state = n.snapshot.state;
  const connectAgain = state === "Error" && n.snapshot.error === "videonotstarting";
  const canConnect = state === "Ready" || state === "KeepAlive" || connectAgain;
  const dims = videoDims(s);
  const gbHour = ((s.bitrateKbps * 3600) / 8 / 1e6).toFixed(1);
  // Only values a preset controls turn the preset into Custom.
  const saveCustom = (patch: Partial<StreamSettings>) => {
    void nova.setSettings({ ...patch, preset: "Custom" });
  };
  const selectPreset = (preset: StreamPreset) => {
    if (preset === "Custom") {
      void nova.setSettings({ preset: "Custom" });
      return;
    }
    void applyPresetWithFeedback(preset);
  };

  return (
    <ScreenShell>
      <div className="set-body nova-scroll">
        <div className="set-top nova-rise">
          <div className="page-head">
            <h1 className="page-title">Picture and stream</h1>
            <Link to="/settings" className="set-back">
              All settings
            </Link>
          </div>
          <div className="set-presets" role="radiogroup" aria-label="Ready-made settings">
            {PRESET_LIST.map((p) => (
              <button
                key={p}
                type="button"
                role="radio"
                aria-checked={s.preset === p}
                className={cn("set-chip", s.preset === p && "set-chip-on")}
                onClick={() => selectPreset(p)}
              >
                {presetLabel(p)}
              </button>
            ))}
          </div>
        </div>

        <div className="set-grid nova-rise-late">
          {/* ——— left column ——— */}
          <div className="set-col">
            <section className="set-group" aria-label="Video">
              <p className="set-kicker">Video</p>
              <Row lab="Resolution" note="Match your screen, or set your own.">
                <Pick
                  options={RESOLUTIONS.map((r) => ({ v: r, lab: resolutionLabel(r) }))}
                  value={s.resolution}
                  onChange={(v) => saveCustom({ resolution: v })}
                  ariaLabel="Resolution"
                />
              </Row>
              {s.resolution === "Custom" && (
                <Row lab="Custom size" note="Width and height in pixels.">
                  <NumField
                    value={s.customWidth}
                    min={320}
                    max={n.capsKnown ? n.caps.maxWidth : 5120}
                    onCommit={(v) => nova.setSettings({ customWidth: v })}
                    ariaLabel="Custom width in pixels"
                  />
                  <span className="set-note">×</span>
                  <NumField
                    value={s.customHeight}
                    min={240}
                    max={2160}
                    onCommit={(v) => nova.setSettings({ customHeight: v })}
                    ariaLabel="Custom height in pixels"
                  />
                </Row>
              )}
              <Row lab="Aspect ratio" note="The shape of the picture.">
                <Pick
                  ariaLabel="Aspect ratio"
                  options={ASPECTS.map((a) => ({ v: a, lab: ASPECT_LABEL[a] }))}
                  value={s.aspectRatio}
                  onChange={(v) => nova.setSettings({ aspectRatio: v })}
                />
              </Row>
              <Row lab="Frame rate" note={n.capsKnown ? `Your cloud PC goes up to ${n.caps.maxFps} fps.` : "Higher is smoother."}>
                <Pick
                  ariaLabel="Frame rate"
                  options={FPS_VALUES.map((f) => ({
                    v: String(f),
                    lab: String(f),
                    dis: n.capsKnown && f > n.caps.maxFps,
                  }))}
                  value={String(s.fps)}
                  onChange={(v) => saveCustom({ fps: Number(v) })}
                />
              </Row>
              <Row
                lab="Video format"
                note={
                  mac
                    ? "Auto picks the best one your Mac and your cloud PC share. AV1 only runs well on a Mac with an M3 chip or newer."
                    : "Auto picks the best one both PCs can use."
                }
              >
                <Pick
                  options={CODECS.map((c) => ({ v: c, lab: codecLabel(c) }))}
                  value={s.codec}
                  onChange={(v) => saveCustom({ codec: v })}
                  ariaLabel="Video format"
                />
              </Row>
              <Row lab="Decoding" note={mac ? "Hardware is faster and saves battery." : "Hardware is faster. Software works on any PC."}>
                <Pick
                  options={DECODERS.map((d) => ({ v: d, lab: d }))}
                  value={s.decoder}
                  onChange={(v) => saveCustom({ decoder: v })}
                  ariaLabel="Decoding"
                />
              </Row>
            </section>

            <section className="set-group" aria-label="Colour">
              <p className="set-kicker">Colour</p>
              <SwitchRow
                lab="HDR"
                note={n.capsKnown && !n.caps.hdr ? "Your cloud PC doesn't offer it." : "Brighter colours. Needs an HDR screen."}
                checked={s.hdr}
                disabled={n.capsKnown && !n.caps.hdr}
                onChange={(v) => saveCustom({ hdr: v })}
                label="High dynamic range"
              />
              <SwitchRow
                lab="Sharper text"
                note={n.capsKnown && !n.caps.yuv444 ? "Your cloud PC doesn't offer it." : "Full colour detail (4:4:4). Uses more data."}
                checked={s.yuv444}
                disabled={n.capsKnown && !n.caps.yuv444}
                onChange={(v) => saveCustom({ yuv444: v })}
                label="Sharper text"
              />
            </section>
          </div>

          {/* ——— right column ——— */}
          <div className="set-col">
            <section className="set-group" aria-label="Quality and smoothness">
              <p className="set-kicker">Quality and smoothness</p>
              <div className="set-row">
                <div className="set-labwrap">
                  <p className="set-lab">Quality</p>
                  <p className="set-note">Higher looks better and needs a faster connection.</p>
                </div>
                <div className="set-bitrate">
                  <div className="set-bitrate-top">
                    <span className="set-bitrate-val">{fmtMbps(s.bitrateKbps)}</span>
                    <span className="set-note">up to {gbHour} GB an hour</span>
                  </div>
                  <input
                    type="range"
                    className="set-range"
                    min={1000}
                    max={100000}
                    step={500}
                    value={s.bitrateKbps}
                    onChange={(e) => saveCustom({ bitrateKbps: Number(e.target.value) })}
                    aria-label="Quality in kilobits per second"
                  />
                </div>
              </div>
              <SwitchRow
                lab="Vsync"
                note="No torn picture, with a tiny bit more delay."
                checked={s.vsync}
                onChange={(v) => saveCustom({ vsync: v })}
                label="Vsync"
              />
              <SwitchRow
                lab="Frame pacing"
                note={s.vsync ? "Smoother motion, with a tiny bit more delay." : "Only works with Vsync on."}
                checked={s.framePacing}
                disabled={!s.vsync}
                onChange={(v) => saveCustom({ framePacing: v })}
                label="Frame pacing"
              />
              <SwitchRow
                lab="Warn me on a bad connection"
                note="Suggests Balanced when more than 2% of the data gets lost. It never changes anything by itself."
                checked={s.autoFallback}
                onChange={(v) => nova.setSettings({ autoFallback: v })}
                label="Auto fallback on packet loss"
              />
              <SwitchRow
                lab="Auto quality"
                note="When the connection is weak for 20 seconds, lowers the picture until you connect again. The stream closes and opens again for that, which takes a few seconds. Off: it only asks first. It never does this while you record."
                checked={s.autoQuality}
                onChange={(v) => nova.setSettings({ autoQuality: v })}
                label="Auto quality"
              />
              <SwitchRow
                lab="Suggest settings before connecting"
                note="Based on the delay to your cloud PC. Not shown when you set your own."
                checked={s.recommendProfile}
                onChange={(v) => nova.setSettings({ recommendProfile: v })}
                label="Recommend a connection profile"
              />
              <Row lab="Packet size" note="1024 to 1500 bytes. 0 is automatic.">
                <NumField
                  value={s.packetSize}
                  min={1024}
                  max={1500}
                  allowZero
                  onCommit={(v) => nova.setSettings({ packetSize: v })}
                  ariaLabel="Packet size in bytes"
                />
              </Row>
            </section>

            <section className="set-group" aria-label="Sound">
              <p className="set-kicker">Sound</p>
              <Row lab="Speakers" note="What you listen on.">
                <Pick
                  ariaLabel="Speakers"
                  options={AUDIOS.map((a) => ({ v: a, lab: AUDIO_LABEL[a] }))}
                  value={s.audio}
                  onChange={(v) => nova.setSettings({ audio: v })}
                />
              </Row>
              <SwitchRow
                lab="Play sound on the cloud PC too"
                checked={s.audioOnHost}
                onChange={(v) => nova.setSettings({ audioOnHost: v })}
                label="Play sound on the cloud PC too"
              />
              {mic.status && (
                <SwitchRow
                  lab="Microphone"
                  note={
                    <>
                      {micText(mic.status, mac)} {shortcut(MIC_HOTKEY, mac)} in the stream switches it.{" "}
                      <MicFix status={mic.status} onClick={mic.openSettings} mac={mac} />
                    </>
                  }
                  checked={mic.status.on}
                  onChange={(on) => void mic.set(on)}
                  label="Microphone"
                />
              )}
            </section>

            <section className="set-group" aria-label="Mouse, keyboard and controller">
              <p className="set-kicker">Mouse, keyboard and controller</p>
              <Row
                lab="Mouse"
                note={`Locked keeps it in the stream, as games need. Free lets it leave at the edge. ${shortcut(MOUSE_MODE_HOTKEY, mac)} switches while you play.`}
              >
                <Pick
                  ariaLabel="Mouse"
                  options={[
                    { v: "locked", lab: "Locked" },
                    { v: "free", lab: "Free" },
                  ]}
                  value={s.absoluteMouse ? "free" : "locked"}
                  onChange={(v) =>
                    nova.setSettings({
                      displayMode: "Fullscreen",
                      absoluteMouse: v === "free",
                    })
                  }
                />
              </Row>
              <Row lab={mac ? "Keys like ⌘Tab go to" : "Keys like Alt+Tab go to"}>
                <Pick
                  options={KEY_CAPTURE.map((k) => ({ v: k, lab: k === "Never" ? Device : KEY_CAPTURE_LABEL[k] }))}
                  value={s.captureSystemKeys}
                  onChange={(v) => nova.setSettings({ captureSystemKeys: v })}
                  ariaLabel={mac ? "Keys like Command Tab go to" : "Keys like Alt+Tab go to"}
                />
              </Row>
              {mac && (
                <SwitchRow
                  lab="Mac shortcuts on your PC"
                  note="⌘C, ⌘V and the like work as Ctrl, ⌘Tab as Alt+Tab. The right ⌘ key stays the Windows key."
                  checked={s.commandShortcuts}
                  onChange={(v) => nova.setSettings({ commandShortcuts: v })}
                  label="Mac shortcuts on your PC"
                />
              )}
              <SwitchRow
                lab="Swap mouse buttons"
                note="Left becomes right."
                checked={s.mouseButtonsSwap}
                onChange={(v) => nova.setSettings({ mouseButtonsSwap: v })}
                label="Swap mouse buttons"
              />
              {/* No Mac has a touchscreen. */}
              {!mac && (
                <SwitchRow
                  lab="Touchscreen as trackpad"
                  note="Tap to click."
                  checked={s.touchscreenTrackpad}
                  onChange={(v) => nova.setSettings({ touchscreenTrackpad: v })}
                  label="Touchscreen as trackpad"
                />
              )}
              <SwitchRow
                lab="Controller works in the background"
                note="Also while another window is in front."
                checked={s.backgroundGamepad}
                onChange={(v) => nova.setSettings({ backgroundGamepad: v })}
                label="Controller works in the background"
              />
              <SwitchRow
                lab="Several controllers"
                note="Up to four at once."
                checked={s.multiController}
                onChange={(v) => nova.setSettings({ multiController: v })}
                label="Several controllers"
              />
              <SwitchRow
                lab="Adjust games for streaming"
                note="Lets your cloud PC change game settings to fit the stream."
                checked={s.gameOptimizations}
                onChange={(v) => nova.setSettings({ gameOptimizations: v })}
                label="Adjust games for streaming"
              />
              <SwitchRow
                lab="Reverse scrolling"
                checked={s.reverseScrollDirection}
                onChange={(v) => nova.setSettings({ reverseScrollDirection: v })}
                label="Reverse scrolling"
              />
              <SwitchRow
                lab="Swap A and B, X and Y"
                note="Like a Nintendo controller."
                checked={s.swapGamepadButtons}
                onChange={(v) => nova.setSettings({ swapGamepadButtons: v })}
                label="Swap A and B, X and Y"
              />
            </section>

            <section className="set-group" aria-label="While streaming">
              <p className="set-kicker">While streaming</p>
              <SwitchRow
                lab="Night mode"
                note="For night plans. Warns you before 9:35 and then ends the stream."
                checked={s.nightMode}
                onChange={(v) => nova.setSettings({ nightMode: v })}
                label="Night mode"
              />
              <SwitchRow
                lab="Keep this screen awake"
                checked={s.keepAwake}
                onChange={(v) => nova.setSettings({ keepAwake: v })}
                label="Keep this screen awake"
              />
              <SwitchRow
                lab="Close the program when the stream ends"
                note="Closes it on the cloud PC. Unsaved work in it is lost."
                checked={s.quitAfter}
                onChange={(v) => nova.setSettings({ quitAfter: v })}
                label="Close the program when the stream ends"
              />
              <SwitchRow
                lab="Mute when I switch windows"
                checked={s.muteOnFocusLoss}
                onChange={(v) => nova.setSettings({ muteOnFocusLoss: v })}
                label="Mute when I switch windows"
              />
              <SwitchRow
                lab="Show the numbers on the picture"
                note={`Frame rate and delay. ${shortcut("Ctrl+F5", mac)} does it too.`}
                checked={s.showPerformanceOverlay}
                onChange={(v) => nova.setSettings({ showPerformanceOverlay: v })}
                label="Show the numbers on the picture"
              />
              <SwitchRow
                lab="Pair without asking"
                checked={s.autoPair}
                onChange={(v) => nova.setSettings({ autoPair: v })}
                label="Pair without asking"
              />
            </section>
          </div>
        </div>
      </div>

      <footer className="set-summary" aria-label="Your next stream">
        <p className="set-summary-line">
          {dims.w}×{dims.h}, {s.fps} fps, {fmtMbps(s.bitrateKbps)}
          <span className="set-summary-note">
            {state === "Streaming"
              ? "Saved. You'll see it the next time you connect."
              : "Saved as you change it."}
          </span>
        </p>
        {canConnect && (
          <Btn
            variant="primary"
            onClick={() => {
              if (connectAgain) nova.clearError();
              void nova.connect(n.settings);
            }}
          >
            {connectAgain ? "Connect again" : "Connect"}
          </Btn>
        )}
      </footer>
    </ScreenShell>
  );
}
