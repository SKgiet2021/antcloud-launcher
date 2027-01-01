"use client";

import { useEffect, useRef, useState } from "react";
import "../../../styles/screens/gpu-settings.css";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { failureText } from "@/lib/nova/failureText";
import { whileShown } from "@/lib/nova/onScreen";
import {
  BridgeEvents,
  BridgeMethods,
  isNovaBridge,
  type GpuInfo,
  type GpuProgram,
  type GpuStatus,
  type NovaBridge,
} from "@/bridge/types";
import { Btn, Toggle } from "../ui";

/** How often the card and the programs are refreshed while the window can be seen. */
export const GPU_POLL_MS = 5000;
/** How long a Copy button says "Copied". */
export const GPU_COPIED_MS = 2000;
/** Models named for one program before the rest are only counted. */
export const GPU_MODELS_SHOWN = 6;

export const GPU_TITLE = "PC graphics card";
export const GPU_SWITCH_LABEL = "Use my PC's graphics card on this Mac";
export const GPU_SWITCH_LINE =
  "AI programs that run on your PC can be used from this Mac, over your private link.";
export const GPU_ALWAYS_NOTE = "Only while your PC is on, and it uses your plan's hours.";
export const GPU_PC_OFF = "Start your PC to use it.";
export const GPU_LINK_OFF = "The private link isn't connected yet.";
export const GPU_OLD_HELPER = "Update the helper on your PC first.";
export const GPU_NO_CARD = "I can't see the graphics card.";
export const GPU_NO_PROGRAM = "No AI program is running on your PC.";
export const GPU_INSTALL_HELP =
  "For chat models, install Ollama on your PC from ollama.com. You can also ask Vega to do it.";
export const GPU_PORT_TAKEN = "Its address on this Mac is used by another program.";
export const GPU_BUSY = "In use now. Your PC stays on until it's done.";
export const GPU_CHECKING = "Checking your PC…";

/** The card as one line, or an honest "can't see" when the PC names none. */
export function gpuCardLine(gpus: readonly GpuInfo[] | null | undefined): string {
  const gpu = gpus?.[0];
  const name = typeof gpu?.name === "string" ? gpu.name.trim() : "";
  if (!name) return GPU_NO_CARD;
  const memoryMB = gpu?.memoryMB;
  if (typeof memoryMB === "number" && Number.isFinite(memoryMB) && memoryMB > 0) {
    const gb = Math.round(memoryMB / 1024);
    if (gb >= 1) return `${name}, ${gb} GB`;
  }
  return name;
}

/** About 80 % of the card's memory, for cards with 4 GB or more. */
export function gpuFitLine(gpus: readonly GpuInfo[] | null | undefined): string | null {
  const memoryMB = gpus?.[0]?.memoryMB;
  if (typeof memoryMB !== "number" || !Number.isFinite(memoryMB) || memoryMB < 4096) return null;
  const gb = Math.round((memoryMB * 0.8) / 1024);
  if (gb < 1) return null;
  return `Fits AI models up to about ${gb} GB`;
}

/** Up to six model names, then how many more there are. */
export function gpuModelsLine(models: readonly string[]): string | null {
  const names = models.map((name) => name.trim()).filter(Boolean);
  if (names.length === 0) return null;
  const shown = names.slice(0, GPU_MODELS_SHOWN).join(", ");
  const more = names.length - GPU_MODELS_SHOWN;
  return more > 0 ? `${shown} and ${more} more` : shown;
}

function findBridge(): NovaBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

function isGpuStatus(value: unknown): value is GpuStatus {
  const status = value as Partial<GpuStatus> | null | undefined;
  return (
    !!status &&
    typeof status === "object" &&
    typeof status.state === "string" &&
    typeof status.on === "boolean" &&
    Array.isArray(status.gpus) &&
    Array.isArray(status.programs)
  );
}

function stateText(state: GpuStatus["state"] | null): string | null {
  switch (state) {
    case "pcOff":
      return GPU_PC_OFF;
    case "linkOff":
      return GPU_LINK_OFF;
    case "oldHelper":
      return GPU_OLD_HELPER;
    default:
      return null;
  }
}

/** "PC graphics card" in Settings (Mac only). */
export function GpuSettings() {
  const n = useNova();
  const on = n.settings.gpuShare === true;
  const [status, setStatus] = useState<GpuStatus | null>(null);
  const [copiedId, setCopiedId] = useState<string | null>(null);
  const revision = useRef(0);
  const copyTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const mounted = useRef(true);

  useEffect(() => {
    if (!on) {
      revision.current++;
      return;
    }
    const bridge = findBridge();
    if (!bridge) return;
    let alive = true;
    const take = (value: unknown) => {
      if (alive && isGpuStatus(value)) {
        revision.current++;
        setStatus(value);
      }
    };
    const ask = () => {
      const ticket = ++revision.current;
      void bridge.invoke<GpuStatus>(BridgeMethods.gpuStatus).then(
        (value) => {
          if (alive && ticket === revision.current && isGpuStatus(value)) setStatus(value);
        },
        () => {},
      );
    };
    const off = bridge.on(BridgeEvents.gpuChanged, take);
    ask();
    const stop = whileShown(ask, GPU_POLL_MS);
    return () => {
      alive = false;
      revision.current++;
      off();
      stop();
    };
  }, [on]);

  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      if (copyTimer.current) clearTimeout(copyTimer.current);
    };
  }, []);

  const copyAddress = async (program: GpuProgram) => {
    if (!program.address) return;
    const clipboard = typeof navigator !== "undefined" ? navigator.clipboard : undefined;
    if (!clipboard || typeof clipboard.writeText !== "function") {
      toast.error("Copy failed", "The clipboard is unavailable.");
      return;
    }
    try {
      await clipboard.writeText(program.address);
    } catch {
      toast.error("Copy failed", "The clipboard is unavailable.");
      return;
    }
    if (!mounted.current) return;
    setCopiedId(program.id);
    if (copyTimer.current) clearTimeout(copyTimer.current);
    copyTimer.current = setTimeout(() => {
      copyTimer.current = null;
      setCopiedId((id) => (id === program.id ? null : id));
    }, GPU_COPIED_MS);
  };

  const openProgram = async (program: GpuProgram) => {
    const bridge = findBridge();
    if (!bridge) return;
    try {
      await bridge.invoke(BridgeMethods.gpuOpen, { id: program.id });
    } catch (error) {
      toast.error("Program not opened", failureText(error));
    }
  };

  const shown = on ? status : null;
  const state = shown?.state ?? null;
  const message = stateText(state);
  const running = shown?.programs.filter((p) => p.running) ?? [];
  const ready = state === "ready";
  const fitLine = ready ? gpuFitLine(shown?.gpus) : null;

  return (
    <div className="gpu-settings">
      <h1 className="set-h">{GPU_TITLE}</h1>
      <div className="set-group">
        <div className="set-row gpu-switch-row">
          <div className="set-row-txt">
            <b>{GPU_SWITCH_LABEL}</b>
            <span>{GPU_SWITCH_LINE}</span>
            <span>{GPU_ALWAYS_NOTE}</span>
          </div>
          <Toggle
            checked={on}
            onChange={(v) => {
              setStatus(null);
              void nova.setSettings({ gpuShare: v });
            }}
            label={GPU_SWITCH_LABEL}
          />
        </div>
      </div>

      {on && (
        <div className="set-group gpu-body">
          {shown?.busy && (
            <p className="gpu-busy" role="status">
              {GPU_BUSY}
            </p>
          )}
          {message && (
            <p className="gpu-state" role="status">
              {message}
            </p>
          )}
          {ready && shown && (
            <>
              <div className="gpu-card">
                <p className="gpu-card-name">{gpuCardLine(shown.gpus)}</p>
                {fitLine && <p className="gpu-card-fit">{fitLine}</p>}
              </div>
              {running.length === 0 ? (
                <div className="gpu-empty">
                  <p className="gpu-empty-line">{GPU_NO_PROGRAM}</p>
                  <p className="gpu-empty-help">{GPU_INSTALL_HELP}</p>
                </div>
              ) : (
                <ul className="gpu-programs" aria-label="AI programs on your PC">
                  {running.map((program) => {
                    const copied = copiedId === program.id;
                    const models = gpuModelsLine(program.models ?? []);
                    return (
                      <li className="gpu-program" key={program.id}>
                        <div className="gpu-program-head">
                          <b className="gpu-program-name">{program.name}</b>
                          {program.address && (
                            <div className="gpu-program-actions">
                              <Btn
                                variant="quiet"
                                className="btn-sm"
                                aria-label={copied ? "Copied" : `Copy ${program.name} address`}
                                onClick={() => void copyAddress(program)}
                              >
                                {copied ? "Copied" : "Copy"}
                              </Btn>
                              {program.web && (
                                <Btn
                                  variant="quiet"
                                  className="btn-sm"
                                  aria-label={`Open ${program.name}`}
                                  onClick={() => void openProgram(program)}
                                >
                                  Open
                                </Btn>
                              )}
                            </div>
                          )}
                        </div>
                        {program.error === "portTaken" ? (
                          <p className="gpu-program-note">{GPU_PORT_TAKEN}</p>
                        ) : program.address ? (
                          <code className="gpu-address">{program.address}</code>
                        ) : null}
                        {models && <p className="gpu-models">{models}</p>}
                      </li>
                    );
                  })}
                </ul>
              )}
            </>
          )}
          {!ready && !message && (
            <p className="gpu-state" role="status">
              {GPU_CHECKING}
            </p>
          )}
        </div>
      )}

      <span className="gpu-sr" role="status" aria-live="polite">
        {copiedId ? "Copied" : ""}
      </span>
    </div>
  );
}
