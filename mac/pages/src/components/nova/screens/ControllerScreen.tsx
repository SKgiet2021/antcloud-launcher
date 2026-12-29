"use client";

import { useEffect, useState, type CSSProperties } from "react";
import "../../../styles/screens/pages.css";
import "../../../styles/screens/controller.css";
import { whileShown } from "@/lib/nova/onScreen";
import { ScreenShell, Btn, Chip, Dot } from "../ui";

/* ————————————————————————————————————————————————————————————————————————————
   Controller test — a live window onto the browser Gamepad API. Polls
   navigator.getGamepads() every 100 ms and shows exactly what the browser
   reports: axes, buttons, timestamp age and (when the browser provides it)
   battery. Nothing here is simulated; an empty list means the browser sees no
   controller.
   ———————————————————————————————————————————————————————————————————————————— */

const POLL_MS = 100;

/** Battery is not in the standard Gamepad type yet; Chrome exposes it. */
interface GamepadBattery {
  level?: number;
  charging?: boolean;
}

type GamepadWithBattery = Gamepad & { battery?: GamepadBattery };

interface PadBattery {
  level: number | null;
  charging: boolean | null;
}

interface PadSnapshot {
  index: number;
  id: string;
  mapping: GamepadMappingType;
  connected: boolean;
  timestamp: number;
  /** performance.now() at the moment this snapshot was read. */
  polledAt: number;
  axes: number[];
  buttons: Array<{ pressed: boolean; touched: boolean; value: number }>;
  battery: PadBattery | null;
}

/** Standard mapping button names, in Gamepad API index order. */
const STANDARD_BUTTONS = [
  "A",
  "B",
  "X",
  "Y",
  "LB",
  "RB",
  "LT",
  "RT",
  "Back",
  "Start",
  "LS",
  "RS",
  "D-pad up",
  "D-pad down",
  "D-pad left",
  "D-pad right",
  "Guide",
  "Touchpad",
];

const STANDARD_AXES = [
  "Left stick X",
  "Left stick Y",
  "Right stick X",
  "Right stick Y",
  "Left trigger",
  "Right trigger",
];

function buttonName(index: number, mapping: GamepadMappingType): string {
  if (mapping === "standard" && index < STANDARD_BUTTONS.length) {
    return STANDARD_BUTTONS[index];
  }
  return `B${index}`;
}

function axisName(index: number, mapping: GamepadMappingType): string {
  if (mapping === "standard" && index < STANDARD_AXES.length) {
    return STANDARD_AXES[index];
  }
  return `Axis ${index}`;
}

/** Two decimals, and no "-0.00" when a stick rests just below zero. */
function fmtAxis(value: number): string {
  if (!Number.isFinite(value)) return "—";
  const clean = Math.abs(value) < 0.005 ? 0 : value;
  return clean.toFixed(2);
}

function fmtAge(pad: PadSnapshot): string {
  if (!Number.isFinite(pad.timestamp) || pad.timestamp <= 0) return "—";
  const age = Math.max(0, Math.round(pad.polledAt - pad.timestamp));
  return `${age} ms ago`;
}

function fmtBattery(battery: PadBattery | null): string {
  if (!battery) return "not reported";
  const parts: string[] = [];
  if (battery.level != null && Number.isFinite(battery.level)) {
    parts.push(`${Math.round(Math.max(0, Math.min(1, battery.level)) * 100)}%`);
  }
  if (battery.charging != null) parts.push(battery.charging ? "charging" : "on battery");
  return parts.length > 0 ? parts.join(" · ") : "not reported";
}

function toSnapshot(gamepad: Gamepad, polledAt: number): PadSnapshot {
  const battery = (gamepad as GamepadWithBattery).battery;
  return {
    index: gamepad.index,
    id: gamepad.id,
    mapping: gamepad.mapping,
    connected: gamepad.connected,
    timestamp: gamepad.timestamp,
    polledAt,
    axes: Array.from(gamepad.axes),
    buttons: Array.from(gamepad.buttons, (b) => ({
      pressed: b.pressed,
      touched: b.touched,
      value: b.value,
    })),
    battery: battery
      ? {
          level: typeof battery.level === "number" ? battery.level : null,
          charging: typeof battery.charging === "boolean" ? battery.charging : null,
        }
      : null,
  };
}

/** Controller test — Gamepad API polled every 100 ms; no fake data. */
export function ControllerScreen() {
  const [pads, setPads] = useState<PadSnapshot[]>([]);
  const [apiNote, setApiNote] = useState<string | null>(null);
  const [rumbleErrors, setRumbleErrors] = useState<Record<number, string>>({});

  useEffect(() => {
    if (typeof navigator === "undefined" || typeof navigator.getGamepads !== "function") {
      setApiNote("The Gamepad API is not available in this browser.");
      return;
    }

    let alive = true;
    const poll = () => {
      if (!alive) return;
      try {
        const now = typeof performance !== "undefined" ? performance.now() : Date.now();
        const next: PadSnapshot[] = [];
        for (const gamepad of navigator.getGamepads()) {
          if (!gamepad || !gamepad.connected) continue;
          next.push(toSnapshot(gamepad, now));
        }
        setPads(next);
        setApiNote(null);
      } catch (err) {
        setApiNote(
          err instanceof Error && err.message
            ? err.message
            : "The browser blocked gamepad access.",
        );
      }
    };

    poll();
    const stop = whileShown(poll, POLL_MS);
    return () => {
      alive = false;
      stop();
    };
  }, []);

  const rumble = async (index: number) => {
    const gamepad =
      typeof navigator !== "undefined" && typeof navigator.getGamepads === "function"
        ? (navigator.getGamepads().find((p) => p?.index === index) ?? null)
        : null;
    const actuator = gamepad?.vibrationActuator;

    if (!actuator || typeof actuator.playEffect !== "function") {
      setRumbleErrors((prev) => ({
        ...prev,
        [index]: "This controller does not report a rumble actuator.",
      }));
      return;
    }

    try {
      await actuator.playEffect("dual-rumble", {
        startDelay: 0,
        duration: 600,
        strongMagnitude: 1,
        weakMagnitude: 1,
      });
      setRumbleErrors((prev) => {
        if (!(index in prev)) return prev;
        const next = { ...prev };
        delete next[index];
        return next;
      });
    } catch (err) {
      setRumbleErrors((prev) => ({
        ...prev,
        [index]:
          err instanceof Error && err.message
            ? err.message
            : "The rumble request was rejected.",
      }));
    }
  };

  return (
    <ScreenShell>
      <div className="page-body nova-scroll">
        <div className="page-head">
          <h1 className="page-title">Controller test</h1>
          <div className="page-actions">
            <Chip tone={pads.length > 0 ? "mint" : "outline"}>
              {pads.length === 0
                ? "None connected"
                : `${pads.length} controller${pads.length === 1 ? "" : "s"}`}
            </Chip>
          </div>
        </div>

        <p className="ctl-lede">
          Press buttons and move the sticks. Everything you do shows up here right away.
        </p>

        {apiNote && (
          <p className="ctl-note mono" role="status">
            {apiNote}
          </p>
        )}

        {pads.length === 0 ? (
          <div className="ctl-empty">
            <p className="ctl-empty-title">
              No controller found
            </p>
            <p className="ctl-empty-sub">
              Connect it by USB or Bluetooth, then press any button on it.
            </p>
          </div>
        ) : (
          <div className="ctl-grid">
            {pads.map((pad) => (
              <ControllerCard
                key={pad.index}
                pad={pad}
                error={rumbleErrors[pad.index]}
                onRumble={() => void rumble(pad.index)}
              />
            ))}
          </div>
        )}
      </div>
    </ScreenShell>
  );
}

function ControllerCard({
  pad,
  error,
  onRumble,
}: {
  pad: PadSnapshot;
  error?: string;
  onRumble: () => void;
}) {
  return (
    <article className="ctl-card" aria-label={`Controller ${pad.index}`}>
      <header className="ctl-card-head">
        <div className="ctl-card-ident">
          <p className="ctl-card-id mono">{pad.id || "Unnamed controller"}</p>
        </div>
        <Chip tone="mint">
          <Dot tone="mint" />
          Connected
        </Chip>
      </header>

      <div className="ctl-stats">
        <span className="ctl-stat mono">
          <span className="ctl-stat-k">Number</span>
          {pad.index + 1}
        </span>
        <span className="ctl-stat mono">
          <span className="ctl-stat-k">Layout</span>
          {pad.mapping === "standard" ? "standard" : "raw"}
        </span>
        <span className="ctl-stat mono">
          <span className="ctl-stat-k">Last input</span>
          {fmtAge(pad)}
        </span>
        <span className="ctl-stat mono">
          <span className="ctl-stat-k">Battery</span>
          {fmtBattery(pad.battery)}
        </span>
      </div>

      <section className="ctl-block">
        <h2 className="ctl-block-h">Sticks and triggers</h2>
        {pad.axes.length === 0 ? (
          <p className="ctl-none">This controller has none.</p>
        ) : (
          <div className="ctl-axes">
            {pad.axes.map((value, i) => (
              <AxisBar key={i} label={axisName(i, pad.mapping)} value={value} />
            ))}
          </div>
        )}
      </section>

      <section className="ctl-block">
        <h2 className="ctl-block-h">Buttons</h2>
        {pad.buttons.length === 0 ? (
          <p className="ctl-none">This controller has none.</p>
        ) : (
          <div className="ctl-buttons">
            {pad.buttons.map((button, i) => {
              const active = button.pressed || button.value > 0.08;
              return (
                <div key={i} className="ctl-btn" data-on={active || undefined}>
                  <span className="ctl-btn-name mono">{buttonName(i, pad.mapping)}</span>
                  <span className="ctl-btn-val mono">{fmtAxis(button.value)}</span>
                </div>
              );
            })}
          </div>
        )}
      </section>

      <footer className="ctl-foot">
        <Btn variant="quiet" className="btn-sm" onClick={onRumble}>
          Make it rumble
        </Btn>
        {error && (
          <p className="ctl-error mono" role="alert">
            {error}
          </p>
        )}
      </footer>
    </article>
  );
}

function AxisBar({ label, value }: { label: string; value: number }) {
  const clamped = Math.max(-1, Math.min(1, Number.isFinite(value) ? value : 0));
  const width = Math.abs(clamped) * 50;
  const fill: CSSProperties =
    clamped < 0
      ? { left: `${50 - width}%`, width: `${width}%` }
      : { left: "50%", width: `${width}%` };

  return (
    <div className="ctl-axis">
      <span className="ctl-axis-name mono" title={label}>
        {label}
      </span>
      <div
        className="ctl-axis-track"
        role="meter"
        aria-label={label}
        aria-valuemin={-1}
        aria-valuemax={1}
        aria-valuenow={Number(clamped.toFixed(2))}
      >
        <span className="ctl-axis-zero" aria-hidden="true" />
        <span className="ctl-axis-fill" style={fill} aria-hidden="true" />
      </div>
      <span className="ctl-axis-val mono">{fmtAxis(clamped)}</span>
    </div>
  );
}
