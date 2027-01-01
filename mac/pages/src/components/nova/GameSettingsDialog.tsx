"use client";

import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import type { Game, GameSettings } from "@/bridge/types";
import { usePlatform, shortcut } from "@/lib/nova/platform";
import { fmtMbps, resolutionLabel } from "@/lib/nova/format";
import { MOUSE_MODE_HOTKEY, type StreamResolution } from "@/lib/nova/types";
import { useNova } from "@/lib/nova/useNova";
import { cn } from "@/lib/utils";
import { Btn } from "./ui";

const RESOLUTIONS: readonly Exclude<StreamResolution, "Custom">[] = ["P360", "P720", "P1080", "P1440", "P2160"];
const FPS_VALUES: readonly number[] = [30, 60, 90, 120, 144, 240];

function Pick({
  options,
  value,
  onChange,
  ariaLabel,
  disabled = false,
}: {
  options: readonly { v: string; lab: string; dis?: boolean }[];
  value: string;
  onChange: (v: string) => void;
  ariaLabel: string;
  disabled?: boolean;
}) {
  return (
    <div className="seg" role="radiogroup" aria-label={ariaLabel} aria-disabled={disabled || undefined}>
      {options.map((o) => {
        const off = disabled || o.dis;
        return (
          <button
            key={o.v}
            type="button"
            role="radio"
            aria-checked={o.v === value}
            aria-disabled={off || undefined}
            disabled={disabled}
            data-dis={o.dis || undefined}
            className={cn("seg-opt", o.v === value && "seg-on")}
            onClick={() => {
              if (!off) onChange(o.v);
            }}
          >
            {o.lab}
          </button>
        );
      })}
    </div>
  );
}

function Row({ lab, note, children }: { lab: string; note?: ReactNode; children: ReactNode }) {
  return (
    <div className="game-settings-row">
      <div className="set-labwrap">
        <p className="set-lab">{lab}</p>
        {note != null && <p className="set-note">{note}</p>}
      </div>
      <div className="set-ctl">{children}</div>
    </div>
  );
}

const sameResolution = "same";
const sameFps = "same";
const sameQuality = "same";
const sameMouse = "same";

/** My own starts at the usual quality, in the steps this dialog can save. */
function ownBitrate(kbps: number): number {
  return Math.min(100000, Math.max(1000, Math.round(kbps / 500) * 500));
}

type SaveUpdate = { wanted: GameSettings | null; saved: GameSettings; saving: boolean };
type SaveListener = (update: SaveUpdate) => void;

interface PendingSave {
  wanted: GameSettings;
  saved: GameSettings;
}

/** One save chain per game, so a reopened dialog joins it instead of racing it. */
const pendingSaves = new Map<string, PendingSave>();
const saveListeners = new Map<string, Set<SaveListener>>();

function subscribeSave(gameId: string, listener: SaveListener): () => void {
  let set = saveListeners.get(gameId);
  if (!set) {
    set = new Set();
    saveListeners.set(gameId, set);
  }
  set.add(listener);
  return () => {
    set.delete(listener);
    if (set.size === 0 && saveListeners.get(gameId) === set) saveListeners.delete(gameId);
  };
}

function tell(gameId: string, update: SaveUpdate) {
  saveListeners.get(gameId)?.forEach((listener) => listener(update));
}

async function runSave(game: Game, entry: PendingSave, onSave: (game: Game, settings: GameSettings) => Promise<boolean>) {
  try {
    let sent: GameSettings;
    do {
      sent = entry.wanted;
      let ok = false;
      try {
        ok = await onSave(game, sent);
      } catch {
        ok = false;
      }
      if (!ok) break;
      entry.saved = sent;
    } while (entry.wanted !== sent);
  } finally {
    const saved = entry.saved;
    if (pendingSaves.get(game.id) === entry) pendingSaves.delete(game.id);
    tell(game.id, { wanted: null, saved, saving: false });
  }
}

function queueSave(
  game: Game,
  next: GameSettings,
  saved: GameSettings,
  onSave: (game: Game, settings: GameSettings) => Promise<boolean>,
) {
  const existing = pendingSaves.get(game.id);
  if (existing) {
    existing.wanted = next;
    tell(game.id, { wanted: next, saved: existing.saved, saving: true });
    return;
  }
  const entry: PendingSave = { wanted: next, saved };
  pendingSaves.set(game.id, entry);
  void runSave(game, entry, onSave);
}

export function GameSettingsDialog({
  game,
  active,
  onClose,
  onSave,
}: {
  game: Game;
  /** The running stream is playing this game through the list. */
  active: boolean;
  onClose: () => void;
  onSave: (game: Game, settings: GameSettings) => Promise<boolean>;
}) {
  const n = useNova();
  const mac = usePlatform();
  const [draft, setDraft] = useState<GameSettings>(() => pendingSaves.get(game.id)?.wanted ?? game.settings);
  const [saving, setSaving] = useState(() => pendingSaves.has(game.id));
  const savedRef = useRef<GameSettings>(pendingSaves.get(game.id)?.saved ?? game.settings);
  const alive = useRef(true);
  const dialogRef = useRef<HTMLDivElement | null>(null);
  const openerRef = useRef<HTMLElement | null>(null);
  const live = active && n.snapshot.state === "Streaming";
  const hotkey = shortcut(MOUSE_MODE_HOTKEY, mac);

  const focusables = () =>
    Array.from(
      dialogRef.current?.querySelectorAll<HTMLElement>(
        'button:not([disabled]), input:not([disabled]), [href], [tabindex]:not([tabindex="-1"])',
      ) ?? [],
    );

  const close = useCallback(() => onClose(), [onClose]);

  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);

  useEffect(() => {
    const listen: SaveListener = (update) => {
      if (!alive.current) return;
      savedRef.current = update.saved;
      setSaving(update.saving);
      setDraft(update.wanted ?? update.saved);
    };
    return subscribeSave(game.id, listen);
  }, [game.id]);

  useEffect(() => {
    openerRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    dialogRef.current?.querySelector<HTMLButtonElement>(".seg-opt[aria-checked='true']")?.focus();
    return () => {
      if (openerRef.current?.isConnected) openerRef.current.focus();
    };
  }, []);

  useEffect(() => {
    const onKeyDown = (event: globalThis.KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        onClose();
        return;
      }
      if (event.key !== "Tab") return;
      const items = focusables();
      if (!items.length) return;
      const index = items.indexOf(document.activeElement as HTMLElement);
      let next: number;
      if (event.shiftKey) {
        next = index <= 0 ? items.length - 1 : index - 1;
      } else {
        next = index === -1 || index === items.length - 1 ? 0 : index + 1;
      }
      event.preventDefault();
      items[next].focus();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [onClose]);

  const change = (patch: Partial<GameSettings>) => {
    const next = { ...(pendingSaves.get(game.id)?.wanted ?? draft), ...patch };
    setDraft(next);
    setSaving(true);
    queueSave(game, next, savedRef.current, onSave);
  };

  const fpsOptions = [
    { v: sameFps, lab: "Usual" },
    ...FPS_VALUES.map((f) => ({
      v: String(f),
      lab: String(f),
      dis: n.capsKnown && f > n.caps.maxFps,
    })),
  ];
  const fpsValue = draft.fps === null ? sameFps : String(draft.fps);
  const bitrate = draft.bitrateKbps;
  const gbHour = bitrate === null ? "0" : ((bitrate * 3600) / 8 / 1e6).toFixed(1);
  const host = typeof document === "undefined" ? null : (document.querySelector(".nova-viewport") ?? document.body);

  const dialog = (
    <div
      ref={dialogRef}
      className="scrim game-settings-scrim"
      role="dialog"
      aria-modal="true"
      aria-labelledby="game-settings-title"
      tabIndex={-1}
    >
      <div className="modal game-settings-dialog" aria-busy={saving || undefined}>
        <h2 id="game-settings-title" className="game-settings-title">
          Set up {game.name}
        </h2>
        <p className="game-settings-intro">
          These apply when you play this game. Your usual settings stay as they are.
        </p>

        <section className="game-settings-group" aria-label="Picture">
          <Row lab="Resolution">
            <Pick
              ariaLabel="Resolution"
              value={draft.resolution ?? sameResolution}
              options={[
                { v: sameResolution, lab: "Usual" },
                ...RESOLUTIONS.map((r) => ({ v: r, lab: resolutionLabel(r) })),
              ]}
              onChange={(v) =>
                void change({ resolution: v === sameResolution ? null : (v as Exclude<StreamResolution, "Custom">) })
              }
            />
          </Row>
          <Row
            lab="Frame rate"
            note={n.capsKnown ? `Your cloud PC goes up to ${n.caps.maxFps} fps.` : "Frames per second. Higher is smoother."}
          >
            <Pick
              ariaLabel="Frame rate"
              value={fpsValue}
              options={fpsOptions}
              onChange={(v) => void change({ fps: v === sameFps ? null : Number(v) })}
            />
          </Row>
          <Row lab="Quality" note="Higher looks better and needs a faster connection.">
            <div className="game-settings-quality">
              <Pick
                ariaLabel="Quality"
                value={bitrate === null ? sameQuality : "own"}
                options={[
                  { v: sameQuality, lab: "Usual" },
                  { v: "own", lab: "My own" },
                ]}
                onChange={(v) =>
                  void change({ bitrateKbps: v === sameQuality ? null : (bitrate ?? ownBitrate(n.settings.bitrateKbps)) })
                }
              />
              {bitrate !== null && (
                <div className="set-bitrate">
                  <div className="set-bitrate-top">
                    <span className="set-bitrate-val">{fmtMbps(bitrate)}</span>
                    <span className="set-note">up to {gbHour} GB an hour</span>
                  </div>
                  <input
                    type="range"
                    className="set-range"
                    min={1000}
                    max={100000}
                    step={500}
                    value={bitrate}
                    onChange={(e) => void change({ bitrateKbps: Number(e.target.value) })}
                    aria-label="Quality in kilobits per second"
                  />
                </div>
              )}
            </div>
          </Row>
        </section>

        <section className="game-settings-group" aria-label="Mouse">
          <Row
            lab="Mouse"
            note={`Locked keeps it in the game. Free lets it leave at the edge. ${hotkey} switches it while you play.`}
          >
            <Pick
              ariaLabel="Mouse"
              value={draft.mouse ?? sameMouse}
              options={[
                { v: sameMouse, lab: "Usual" },
                { v: "locked", lab: "Locked" },
                { v: "free", lab: "Free" },
              ]}
              onChange={(v) => void change({ mouse: v === sameMouse ? null : (v as "locked" | "free") })}
            />
          </Row>
        </section>

        <div className="game-settings-hint" role="status" aria-live="polite">
          <p>
            {live
              ? "Picture changes apply the next time you connect for this game. This stream keeps its picture."
              : "Changes apply the next time you connect to play this game. An open stream keeps its picture."}
          </p>
          {live && <p>{`Mouse changes apply now. ${hotkey} still switches it for this stream.`}</p>}
        </div>

        <div className="game-settings-actions">
          <Btn variant="primary" onClick={close}>
            Done
          </Btn>
        </div>
      </div>
    </div>
  );

  return host ? createPortal(dialog, host) : null;
}
