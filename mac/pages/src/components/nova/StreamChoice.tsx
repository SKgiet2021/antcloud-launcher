"use client";

import { nova, useNova } from "@/lib/nova/useNova";
import { resolutionLabel } from "@/lib/nova/format";
import type { StreamResolution } from "@/lib/nova/types";

const RESOLUTIONS: ReadonlyArray<{ value: StreamResolution; label: string; width: number }> = [
  { value: "P720", label: "720p", width: 1280 },
  { value: "P1080", label: "1080p", width: 1920 },
  { value: "P1440", label: "1440p", width: 2560 },
  { value: "P2160", label: "4K", width: 3840 },
];
const FPS = [60, 90, 120, 144];
const BITRATES = [10_000, 20_000, 30_000, 50_000, 80_000];

/** The saved value always stays visible, even when it is not a usual step. */
const withCurrent = (steps: number[], current: number) =>
  steps.includes(current) ? steps : [...steps, current].sort((a, b) => a - b);

function Choice<T extends string | number>({
  label,
  options,
  value,
  onPick,
}: {
  label: string;
  options: Array<{ value: T; label: string; disabled?: boolean }>;
  value: T;
  onPick: (value: T) => void;
}) {
  return (
    <div className="ready-choice-row">
      <span className="lab">{label}</span>
      <div className="seg" role="radiogroup" aria-label={label}>
        {options.map((o) => (
          <button
            key={String(o.value)}
            type="button"
            role="radio"
            aria-checked={o.value === value}
            disabled={o.disabled}
            className={o.value === value ? "seg-opt seg-on" : "seg-opt"}
            onClick={() => onPick(o.value)}
          >
            {o.label}
          </button>
        ))}
      </div>
    </div>
  );
}

/** Resolution, frame rate and bitrate for the next connect, saved on click. */
export function StreamChoice() {
  const n = useNova();
  const s = n.settings;
  const resolutions = RESOLUTIONS.map((r) => ({
    value: r.value,
    label: r.label,
    disabled: n.capsKnown && r.width > n.caps.maxWidth,
  }));
  if (!RESOLUTIONS.some((r) => r.value === s.resolution)) {
    resolutions.push({
      value: s.resolution,
      label: s.resolution === "Custom" ? `${s.customWidth}×${s.customHeight}` : resolutionLabel(s.resolution),
      disabled: false,
    });
  }
  return (
    <div className="ready-choice">
      <Choice
        label="Resolution"
        options={resolutions}
        value={s.resolution}
        onPick={(resolution) => void nova.setSettings({ resolution, preset: "Custom" })}
      />
      <Choice
        label="Frame rate"
        options={withCurrent(FPS, s.fps).map((value) => ({
          value,
          label: `${value}`,
          disabled: n.capsKnown && value > n.caps.maxFps,
        }))}
        value={s.fps}
        onPick={(fps) => void nova.setSettings({ fps, preset: "Custom" })}
      />
      <Choice
        label="Quality, Mbps"
        options={withCurrent(BITRATES, s.bitrateKbps).map((value) => ({ value, label: `${value / 1000}` }))}
        value={s.bitrateKbps}
        onPick={(bitrateKbps) => void nova.setSettings({ bitrateKbps, preset: "Custom" })}
      />
    </div>
  );
}
