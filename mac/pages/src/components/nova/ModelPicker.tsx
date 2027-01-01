"use client";

import { useEffect, useId, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from "react";
import { createPortal } from "react-dom";
import type { VegaJob, VegaModel, VegaModelPick, VegaService } from "@/bridge/types";
import type { ServiceModels } from "@/lib/nova/vega";
import {
  compareModelNames,
  formatVegaContext,
  vegaModelIsMultiPurpose,
  vegaModelMissingForJob,
} from "@/lib/nova/vegaModel";
import { failureText } from "@/lib/nova/failureText";
import { cn } from "@/lib/utils";
import { Btn } from "./ui";
import { ModelSymbols, SymbolIcon, type VegaSymbolName } from "./ModelSymbols";

/* ————————————————————————————————————————————————————————————————————————————
   The model picker: every service's models for one job, with what each can
   do. It opens over the page like the app's other dialogs, keeps focus inside
   and hands it back when it closes. Long lists draw 100 rows at a time.
   ———————————————————————————————————————————————————————————————————————————— */

const PAGE_SIZE = 100;

interface PickerEntry {
  service: VegaService;
  model: VegaModel;
  key: string;
}

type ChipId = "all" | "image" | "hears" | "speaks" | "live" | "video" | "multi";

const CHIPS: ReadonlyArray<{
  id: ChipId;
  label: string;
  symbol?: VegaSymbolName;
  test?: (model: VegaModel) => boolean;
}> = [
  { id: "all", label: "All", symbol: "all" },
  { id: "image", label: "Sees pictures", symbol: "image", test: (model) => model.takes.includes("image") },
  { id: "hears", label: "Hears", symbol: "hears", test: (model) => model.takes.includes("audio") },
  { id: "speaks", label: "Speaks", symbol: "speaks", test: (model) => model.gives.includes("audio") },
  { id: "live", label: "Live", symbol: "live", test: (model) => model.kind === "live" },
  { id: "video", label: "Video", symbol: "video", test: (model) => model.takes.includes("video") },
  { id: "multi", label: "Multi-purpose", symbol: "multi", test: (model) => vegaModelIsMultiPurpose(model) },
];

function sortEntries(job: VegaJob, entries: PickerEntry[]): PickerEntry[] {
  return entries.sort((a, b) => {
    const suggested = Number(b.model.suggested.includes(job)) - Number(a.model.suggested.includes(job));
    if (suggested !== 0) return suggested;
    return compareModelNames(a.model.name, b.model.name);
  });
}

export { compareModelNames };

export interface ModelPickerProps {
  job: VegaJob;
  jobTitle: string;
  note?: string;
  services: VegaService[];
  modelsByService: Record<string, ServiceModels | undefined>;
  current: VegaModelPick;
  opener: HTMLElement | null;
  onClose: () => void;
  onPick: (service: string, model: string) => Promise<boolean>;
  onCheckAgain: (service: string) => void;
  saveError?: string | null;
}

export function ModelPicker({
  job,
  jobTitle,
  note,
  services,
  modelsByService,
  current,
  opener,
  onClose,
  onPick,
  onCheckAgain,
  saveError,
}: ModelPickerProps) {
  const titleId = useId();
  const dialogRef = useRef<HTMLDivElement>(null);
  const searchRef = useRef<HTMLInputElement>(null);
  const optionRefs = useRef<Array<HTMLButtonElement | null>>([]);
  const openerRef = useRef(opener);
  const closeRef = useRef(onClose);
  const focusOthersRef = useRef(false);
  closeRef.current = onClose;

  const [query, setQuery] = useState("");
  const [chip, setChip] = useState<ChipId>("all");
  const [showOthers, setShowOthers] = useState(false);
  const [limit, setLimit] = useState(PAGE_SIZE);
  const [activeIndex, setActiveIndex] = useState(0);
  const [warning, setWarning] = useState<PickerEntry | null>(null);
  const [saving, setSaving] = useState(false);
  const [localError, setLocalError] = useState<string | null>(null);
  const [customName, setCustomName] = useState("");
  const [customService, setCustomService] = useState(current.service || services[0]?.id || "");

  const allEntries = useMemo(() => {
    const list: PickerEntry[] = [];
    for (const service of services) {
      const loaded = modelsByService[service.id];
      for (const model of loaded?.models ?? []) {
        list.push({ service, model, key: `${service.id}:${model.id}` });
      }
    }
    return list;
  }, [services, modelsByService]);

  const { good, others } = useMemo(() => {
    const needle = query.trim().toLowerCase();
    const chipDef = CHIPS.find((item) => item.id === chip);
    const goodList: PickerEntry[] = [];
    const otherList: PickerEntry[] = [];
    for (const entry of allEntries) {
      if (chipDef?.test && !chipDef.test(entry.model)) continue;
      if (needle) {
        const haystack = `${entry.model.name} ${entry.model.id} ${entry.service.name}`.toLowerCase();
        if (!haystack.includes(needle)) continue;
      }
      if (entry.model.fits.includes(job)) goodList.push(entry);
      else otherList.push(entry);
    }
    return { good: sortEntries(job, goodList), others: sortEntries(job, otherList) };
  }, [allEntries, chip, job, query]);

  const goodShown = good.slice(0, limit);
  const othersShown = showOthers ? others.slice(0, Math.max(0, limit - goodShown.length)) : [];
  const visibleEntries = showOthers ? [...goodShown, ...othersShown] : goodShown;
  const totalCount = good.length + (showOthers ? others.length : 0);
  const hasMore = totalCount > visibleEntries.length;
  const firstEnabledIndex = visibleEntries.findIndex((entry) => entry.model.kind !== "other");
  const activeEnabled =
    activeIndex >= 0 &&
    activeIndex < visibleEntries.length &&
    visibleEntries[activeIndex]?.model.kind !== "other";
  const tabStopIndex = activeEnabled ? activeIndex : firstEnabledIndex;
  const loadingServices = services.filter((service) => modelsByService[service.id]?.status === "loading");
  const failedServices = services.filter((service) => {
    const loaded = modelsByService[service.id];
    return loaded?.status === "error" && Boolean(loaded.error);
  });
  const serviceIssue = loadingServices.length > 0 || failedServices.length > 0;

  useEffect(() => {
    setLimit(PAGE_SIZE);
    setActiveIndex(0);
  }, [query, chip, job, showOthers]);

  useEffect(() => {
    if (!showOthers || !focusOthersRef.current) return;
    focusOthersRef.current = false;
    let index = goodShown.length;
    while (index < visibleEntries.length && visibleEntries[index]?.model.kind === "other") index += 1;
    if (index >= visibleEntries.length) return;
    setActiveIndex(index);
    optionRefs.current[index]?.focus();
  }, [showOthers, goodShown.length, visibleEntries]);

  useEffect(() => {
    const previous = openerRef.current;
    searchRef.current?.focus();
    return () => {
      if (previous && previous.isConnected && typeof previous.focus === "function") previous.focus();
    };
  }, []);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        closeRef.current();
        return;
      }
      if (event.key !== "Tab") return;
      const root = dialogRef.current;
      if (!root) return;
      const items = Array.from(
        root.querySelectorAll<HTMLElement>("button, input, select, [href], [tabindex]"),
      ).filter(
        (element) =>
          !element.hasAttribute("disabled") &&
          element.tabIndex >= 0 &&
          element.getAttribute("aria-hidden") !== "true",
      );
      if (items.length === 0) return;
      const index = items.indexOf(document.activeElement as HTMLElement);
      let next: number;
      if (event.shiftKey) next = index <= 0 ? items.length - 1 : index - 1;
      else next = index === -1 || index === items.length - 1 ? 0 : index + 1;
      event.preventDefault();
      items[next].focus();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  const focusOption = (from: number, direction: 1 | -1) => {
    let index = from + direction;
    while (index >= 0 && index < visibleEntries.length) {
      const entry = visibleEntries[index];
      if (entry && entry.model.kind !== "other") {
        setActiveIndex(index);
        optionRefs.current[index]?.focus();
        return;
      }
      index += direction;
    }
  };

  const confirmPick = async (service: string, model: string) => {
    if (saving) return;
    setSaving(true);
    setLocalError(null);
    try {
      await onPick(service, model);
    } catch (reason) {
      setLocalError(failureText(reason, "That was not saved. Try again."));
    } finally {
      setSaving(false);
    }
  };

  const chooseEntry = async (entry: PickerEntry) => {
    if (saving) return;
    if (entry.model.kind === "other") return;
    if (!entry.model.fits.includes(job)) {
      setWarning(entry);
      setLocalError(null);
      return;
    }
    await confirmPick(entry.service.id, entry.model.id);
  };

  const submitOwn = async () => {
    const name = customName.trim();
    const service = services.some((item) => item.id === customService)
      ? customService
      : (services[0]?.id ?? "");
    if (!name || !service) return;
    await confirmPick(service, name);
  };

  const onOptionKeyDown = (event: ReactKeyboardEvent<HTMLButtonElement>, index: number) => {
    if (event.key === "ArrowDown") {
      event.preventDefault();
      event.stopPropagation();
      focusOption(index, 1);
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      event.stopPropagation();
      focusOption(index, -1);
    } else if (event.key === "Home") {
      event.preventDefault();
      focusOption(-1, 1);
    } else if (event.key === "End") {
      event.preventDefault();
      focusOption(visibleEntries.length, -1);
    } else if (event.key === "Enter") {
      event.preventDefault();
      const entry = visibleEntries[index];
      if (entry && entry.model.kind !== "other") void chooseEntry(entry);
    }
  };

  const renderOption = (entry: PickerEntry, index: number) => {
    const disabled = entry.model.kind === "other";
    const selected = current.service === entry.service.id && current.model === entry.model.id;
    const suggested = entry.model.suggested.includes(job);
    return (
      <button
        key={entry.key}
        ref={(element) => {
          optionRefs.current[index] = element;
        }}
        type="button"
        role="option"
        aria-selected={selected}
        aria-disabled={disabled || undefined}
        disabled={disabled}
        tabIndex={!disabled && index === tabStopIndex ? 0 : -1}
        className={cn(
          "vega-opt",
          index === activeIndex && "vega-opt-active",
          disabled && "vega-opt-off",
          selected && "vega-opt-picked",
        )}
        data-model-id={entry.model.id}
        data-service-id={entry.service.id}
        onClick={() => {
          if (!disabled) void chooseEntry(entry);
        }}
        onFocus={() => setActiveIndex(index)}
        onKeyDown={(event) => onOptionKeyDown(event, index)}
      >
        <ModelSymbols model={entry.model} />
        <span className="vega-opt-main">
          <span className="vega-opt-name">{entry.model.name}</span>
          {entry.model.name !== entry.model.id && <span className="vega-opt-id mono">{entry.model.id}</span>}
        </span>
        <span className="vega-opt-meta">
          {services.length > 1 && <span className="vega-opt-service">{entry.service.name}</span>}
          {entry.model.context != null && (
            <span className="vega-opt-context">{formatVegaContext(entry.model.context)}</span>
          )}
          {suggested && <span className="vega-suggested">Suggested</span>}
        </span>
      </button>
    );
  };

  const selectedServiceId = services.some((item) => item.id === customService)
    ? customService
    : (services[0]?.id ?? "");
  const warningText = warning ? vegaModelMissingForJob(warning.model, job) : null;
  const errorText = localError ?? saveError ?? null;

  const host =
    typeof document === "undefined" ? null : (document.querySelector(".nova-viewport") ?? document.body);

  const content = (
    <div
      ref={dialogRef}
      className="scrim vega-picker-scrim"
      role="dialog"
      aria-modal="true"
      aria-labelledby={titleId}
      onMouseDown={(event) => {
        if (event.target === event.currentTarget && !saving) onClose();
      }}
    >
      <div className="modal vega-picker" aria-busy={saving || undefined}>
        <div className="vega-picker-head">
          <div className="vega-picker-heading">
            <h2 id={titleId} className="vega-picker-title">
              Choose a model
            </h2>
            <p className="vega-picker-for">{jobTitle}</p>
            {note && <p className="vega-picker-note">{note}</p>}
          </div>
          <Btn variant="ghost" className="btn-sm" disabled={saving} onClick={onClose}>
            Close
          </Btn>
        </div>

        <input
          ref={searchRef}
          type="search"
          className="sched-input vega-picker-search"
          aria-label="Search models"
          placeholder="Search models"
          value={query}
          autoComplete="off"
          autoCapitalize="off"
          autoCorrect="off"
          spellCheck={false}
          onChange={(event) => setQuery(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === "ArrowDown") {
              event.preventDefault();
              focusOption(-1, 1);
            } else if (event.key === "ArrowUp") {
              event.preventDefault();
              focusOption(visibleEntries.length, -1);
            }
          }}
        />

        <div className="vega-chips" role="group" aria-label="Filter models">
          {CHIPS.map((item) => (
            <button
              key={item.id}
              type="button"
              className={cn("vega-chip", chip === item.id && "vega-chip-on")}
              aria-pressed={chip === item.id}
              aria-label={item.label}
              onClick={() => setChip(item.id)}
            >
              {item.symbol && <SymbolIcon name={item.symbol} size={14} />}
              <span>{item.label}</span>
            </button>
          ))}
        </div>
        <p className="vega-chip-legend">Symbols show what each model takes in and gives out.</p>

        <div className="vega-picker-body">
          {errorText && (
            <p className="vega-error vega-picker-error" role="alert">
              {errorText}
            </p>
          )}
          {warning && warningText && (
            <div className="vega-warning" role="alert">
              <p>{warningText}</p>
              <div className="vega-warning-actions">
                <Btn
                  variant="primary"
                  className="btn-sm"
                  disabled={saving}
                  onClick={() => void confirmPick(warning.service.id, warning.model.id)}
                >
                  Use it anyway
                </Btn>
                <Btn variant="ghost" className="btn-sm" disabled={saving} onClick={() => setWarning(null)}>
                  Cancel
                </Btn>
              </div>
            </div>
          )}

          {loadingServices.length > 0 && (
            <p className="vega-pick-empty" role="status">
              Getting the models…
            </p>
          )}
          {failedServices.map((service) => (
            <div key={service.id} className="vega-service-error" role="alert">
              <b>{service.name}</b>
              <span>{modelsByService[service.id]?.error}</span>
              <Btn
                variant="quiet"
                className="btn-sm"
                aria-label={`Try again for ${service.name}`}
                onClick={() => onCheckAgain(service.id)}
              >
                Try again
              </Btn>
            </div>
          ))}

          {visibleEntries.length === 0 && good.length === 0 && !showOthers && !serviceIssue && (
            <p className="vega-pick-empty">No models fit this job yet.</p>
          )}

          {goodShown.length > 0 && (
            <section className="vega-pick-section" aria-label="Good for this">
              <h3 className="vega-pick-h">Good for this</h3>
              <div role="listbox" aria-label={`Models for ${jobTitle}`} className="vega-pick-list">
                {goodShown.map((entry, index) => renderOption(entry, index))}
              </div>
            </section>
          )}

          {others.length > 0 && !showOthers && (
            <div className="vega-pick-more">
              <Btn
                variant="ghost"
                className="btn-sm"
                disabled={saving}
                onClick={() => {
                  focusOthersRef.current = true;
                  setShowOthers(true);
                }}
              >
                Show {others.length} {others.length === 1 ? "other" : "others"}
              </Btn>
            </div>
          )}

          {showOthers && othersShown.length > 0 && (
            <section className="vega-pick-section" aria-label="Others">
              <h3 className="vega-pick-h">Others</h3>
              <div role="listbox" aria-label={`Other models for ${jobTitle}`} className="vega-pick-list">
                {othersShown.map((entry, index) => renderOption(entry, goodShown.length + index))}
              </div>
            </section>
          )}

          {showOthers && good.length === 0 && othersShown.length === 0 && (
            <p className="vega-pick-empty">No other models match.</p>
          )}

          {totalCount > 0 && hasMore && (
            <div className="vega-pick-more">
              <span className="vega-pick-count">
                Showing {visibleEntries.length} of {totalCount}
              </span>
              <Btn
                variant="ghost"
                className="btn-sm"
                disabled={saving}
                onClick={() => setLimit((value) => value + PAGE_SIZE)}
              >
                Show more
              </Btn>
            </div>
          )}

          {services.length > 0 && (
            <div className="vega-type-own">
              <h3 className="vega-pick-h">Type a name yourself</h3>
              <div className="vega-type-row">
                <input
                  type="text"
                  className="sched-input vega-picker-name"
                  aria-label="Model name"
                  placeholder="Type the model name"
                  value={customName}
                  maxLength={300}
                  autoComplete="off"
                  autoCapitalize="off"
                  autoCorrect="off"
                  spellCheck={false}
                  onChange={(event) => setCustomName(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === "Enter") {
                      event.preventDefault();
                      void submitOwn();
                    }
                  }}
                />
                {services.length > 1 && (
                  <select
                    className="sched-input vega-picker-service"
                    aria-label="Service for the model name"
                    value={selectedServiceId}
                    onChange={(event) => setCustomService(event.target.value)}
                  >
                    {services.map((service) => (
                      <option key={service.id} value={service.id}>
                        {service.name}
                      </option>
                    ))}
                  </select>
                )}
                <Btn
                  variant="quiet"
                  className="btn-sm"
                  disabled={saving || customName.trim() === "" || selectedServiceId === ""}
                  onClick={() => void submitOwn()}
                >
                  Use this name
                </Btn>
              </div>
            </div>
          )}

          {services.length === 0 && (
            <p className="vega-pick-empty">Add a service first to pick a model.</p>
          )}
        </div>
      </div>
    </div>
  );

  return host ? createPortal(content, host) : null;
}
