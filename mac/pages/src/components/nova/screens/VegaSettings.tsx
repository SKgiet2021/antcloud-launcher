"use client";

import {
  useEffect,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
} from "react";
import "../../../styles/screens/vega-settings.css";
import { toast } from "@/lib/nova/useNova";
import { confirmActionDialog } from "@/lib/nova/stopDialog";
import { failureText } from "@/lib/nova/failureText";
import {
  VEGA_PRESETS,
  VEGA_PRESET_BY_ID,
  compareModelNames,
  type VegaApi,
  type ServiceModels,
  useVega,
  vegaAddressHost,
  vegaAgentChoice,
  vegaConfirmChoice,
  vegaNextStep,
} from "@/lib/nova/vega";
import type {
  VegaAddServiceInput,
  VegaAgent,
  VegaConfirm,
  VegaFormat,
  VegaJob,
  VegaModel,
  VegaModelPick,
  VegaService,
  VegaSettings as VegaSettingsData,
  VegaSettingsPatch,
  VegaState,
  VegaTestResult,
} from "@/bridge/types";
import { Btn, KeyCap, Seg, Toggle } from "../ui";
import { ModelPicker } from "../ModelPicker";
import { ModelSymbols } from "../ModelSymbols";

type ErrorKey = "top" | "brain" | "hearing" | "speaking" | "live" | "search" | "how" | "agent" | "confirm";
type ResultKey = VegaJob | "search";
type AddChoice = (typeof VEGA_PRESETS)[number]["id"] | "other";

/** The server an address leads to, or "" while it is no address yet. */
function serviceOrigin(address: string): string {
  try {
    const { protocol, origin } = new URL(address.trim());
    return protocol === "https:" || protocol === "http:" ? origin : "";
  } catch {
    return "";
  }
}

const AGENT_OPTIONS: ReadonlyArray<{ id: VegaAgent; title: string; description: string }> = [
  {
    id: "live",
    title: "Google Live only",
    description: "Fast. The live voice sees your PC and does everything itself. Needs only a Google key.",
  },
  {
    id: "both",
    title: "Google Live and assistant",
    description:
      "The live voice does the quick things and gives long, hard jobs to your assistant. Slower, but more thorough. Needs a Google key and an assistant model.",
  },
];

const CONFIRM_OPTIONS: ReadonlyArray<{ id: VegaConfirm; title: string; description: string }> = [
  {
    id: "click",
    title: "Normal",
    description: "Before anything risky, Vega shows you what she will do and waits for your click on Go ahead.",
  },
  {
    id: "voice",
    title: "Full Jarvis mode",
    description: "No clicking. While you talk to Vega she gets on with it. Before big things, like deleting, sending or paying, she asks out loud and your spoken yes is enough.",
  },
];

interface ChoiceOption<Id extends string> {
  id: Id;
  title: string;
  description: string;
}

/** Cards as one radio group: click or use the arrow keys, Home and End to pick. */
function ChoiceCards<Id extends string>({
  labelledBy,
  options,
  value,
  busy,
  onChoose,
}: {
  labelledBy: string;
  options: ReadonlyArray<ChoiceOption<Id>>;
  value: Id;
  busy: boolean;
  onChoose: (id: Id) => void;
}) {
  const cardRefs = useRef<Array<HTMLButtonElement | null>>([]);
  const prefix = labelledBy.replace(/-title$/, "");

  const onKeyDown = (event: ReactKeyboardEvent<HTMLButtonElement>, index: number) => {
    if (busy) return;
    let next: number;
    switch (event.key) {
      case "ArrowRight":
      case "ArrowDown":
        next = (index + 1) % options.length;
        break;
      case "ArrowLeft":
      case "ArrowUp":
        next = (index + options.length - 1) % options.length;
        break;
      case "Home":
        next = 0;
        break;
      case "End":
        next = options.length - 1;
        break;
      default:
        return;
    }
    event.preventDefault();
    cardRefs.current[next]?.focus();
    if (options[next].id !== value) onChoose(options[next].id);
  };

  return (
    <div
      className="vega-agent-cards"
      role="radiogroup"
      aria-labelledby={labelledBy}
      aria-busy={busy || undefined}
    >
      {options.map((option, index) => {
        const checked = value === option.id;
        const titleId = `${prefix}-${option.id}-title`;
        const descId = `${prefix}-${option.id}-desc`;
        return (
          <button
            key={option.id}
            ref={(element) => {
              cardRefs.current[index] = element;
            }}
            type="button"
            role="radio"
            aria-checked={checked}
            aria-labelledby={titleId}
            aria-describedby={descId}
            aria-disabled={busy || undefined}
            tabIndex={checked ? 0 : -1}
            className="vega-agent-card"
            onClick={() => {
              if (!busy) onChoose(option.id);
            }}
            onKeyDown={(event) => onKeyDown(event, index)}
          >
            <span className="vega-agent-mark" aria-hidden="true" />
            <span className="vega-agent-copy">
              <span id={titleId} className="vega-agent-name">
                {option.title}
              </span>
              <span id={descId} className="vega-agent-desc">
                {option.description}
              </span>
            </span>
          </button>
        );
      })}
    </div>
  );
}

interface AgentHintAction {
  label: string;
  run: (opener: HTMLElement) => void;
}

interface AgentHintData {
  kind: string;
  text: string;
  action?: AgentHintAction;
}

function AgentHintLine({ hint }: { hint: AgentHintData }) {
  const action = hint.action;
  return (
    <div className="vega-agent-hint" data-agent-hint={hint.kind}>
      <span>{hint.text}</span>
      {action && (
        <Btn
          variant="quiet"
          className="btn-sm"
          onClick={(event) => action.run(event.currentTarget)}
        >
          {action.label}
        </Btn>
      )}
    </div>
  );
}

const ADD_CHOICES: ReadonlyArray<{ id: AddChoice; label: string }> = [
  ...VEGA_PRESETS.map((preset) => ({ id: preset.id as AddChoice, label: preset.name })),
  { id: "other", label: "Other" },
];

const JOB_TITLE: Record<VegaJob, string> = {
  brain: "Main model",
  hearing: "Listening",
  speaking: "Answers aloud",
  live: "Live conversation",
};

function Row({
  title,
  note,
  below,
  children,
}: {
  title: string;
  note?: string;
  below?: ReactNode;
  children?: ReactNode;
}) {
  return (
    <div className="set-row vega-row">
      <div className="set-row-txt">
        <b>{title}</b>
        {note && <span>{note}</span>}
        {below}
      </div>
      {children != null && <div className="vega-control">{children}</div>}
    </div>
  );
}

/**
 * A text field that saves when it is left or on Enter, never on each letter.
 * What was typed stays in the field when the save fails.
 */
function TextField({
  label,
  value,
  onCommit,
  placeholder,
  maxLength = 300,
}: {
  label: string;
  value: string;
  onCommit: (value: string) => Promise<boolean>;
  placeholder?: string;
  maxLength?: number;
}) {
  const [draft, setDraft] = useState<string | null>(null);
  const shown = draft ?? value;

  const commit = async () => {
    if (draft === null) return;
    const next = draft.trim();
    if (next === value) {
      setDraft(null);
      return;
    }
    const ok = await onCommit(next);
    // Letters typed while the save ran are a newer draft; keep them.
    if (ok) setDraft((current) => (current === draft ? null : current));
  };

  return (
    <input
      type="text"
      className="sched-input vega-input"
      aria-label={label}
      placeholder={placeholder}
      value={shown}
      maxLength={maxLength}
      autoComplete="off"
      autoCapitalize="off"
      autoCorrect="off"
      spellCheck={false}
      onChange={(event) => setDraft(event.target.value)}
      onBlur={() => void commit()}
      onKeyDown={(event) => {
        if (event.key === "Enter") {
          event.preventDefault();
          void commit();
        } else if (event.key === "Escape") {
          setDraft(null);
        }
      }}
    />
  );
}

/** The TinyFish key: saved in the Keychain, never shown again once saved. */
function SearchKeyField({
  saved,
  focus,
  onFocused,
  onSave,
  onRemove,
}: {
  saved: boolean;
  focus?: boolean;
  onFocused?: () => void;
  onSave: (key: string) => Promise<void>;
  onRemove: () => Promise<void>;
}) {
  const [draft, setDraft] = useState("");
  const [editing, setEditing] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const fieldRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (!focus || (saved && !editing)) return;
    fieldRef.current?.focus();
    onFocused?.();
  }, [focus, saved, editing, onFocused]);

  const submit = async () => {
    const key = draft.trim();
    if (!key || busy) return;
    setBusy(true);
    setError(null);
    try {
      await onSave(key);
      setDraft("");
      setEditing(false);
    } catch (reason) {
      setError(failureText(reason, "The key could not be saved. Try again."));
    } finally {
      setBusy(false);
    }
  };

  const remove = async () => {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      await onRemove();
      setDraft("");
      setEditing(false);
    } catch (reason) {
      setError(failureText(reason, "The key could not be removed. Try again."));
    } finally {
      setBusy(false);
    }
  };

  if (saved && !editing) {
    return (
      <div className="vega-key">
        <div className="vega-key-saved">
          <span className="vega-key-state">Saved in your Keychain</span>
          <Btn
            variant="quiet"
            className="btn-sm"
            aria-label="Replace TinyFish key"
            disabled={busy}
            onClick={() => {
              setDraft("");
              setError(null);
              setEditing(true);
            }}
          >
            Replace
          </Btn>
          <Btn
            variant="ghost"
            className="btn-sm"
            aria-label="Remove TinyFish key"
            disabled={busy}
            onClick={() => void remove()}
          >
            Remove
          </Btn>
        </div>
        {error && (
          <p className="vega-error" role="alert">
            {error}
          </p>
        )}
      </div>
    );
  }

  return (
    <div className="vega-key">
      <div className="vega-key-edit">
        <input
          ref={fieldRef}
          type="password"
          className="sched-input vega-input"
          aria-label="TinyFish key"
          placeholder="Paste the key"
          value={draft}
          autoComplete="off"
          autoCapitalize="off"
          autoCorrect="off"
          spellCheck={false}
          maxLength={512}
          disabled={busy}
          onChange={(event) => setDraft(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === "Enter") {
              event.preventDefault();
              void submit();
            } else if (event.key === "Escape" && saved) {
              setDraft("");
              setError(null);
              setEditing(false);
            }
          }}
        />
        <Btn
          variant="quiet"
          className="btn-sm"
          aria-label="Save TinyFish key"
          disabled={busy || draft.trim() === ""}
          onClick={() => void submit()}
        >
          {busy ? "Saving…" : "Save key"}
        </Btn>
        {saved && editing && (
          <Btn
            variant="ghost"
            className="btn-sm"
            aria-label="Cancel TinyFish key"
            disabled={busy}
            onClick={() => {
              setDraft("");
              setError(null);
              setEditing(false);
            }}
          >
            Cancel
          </Btn>
        )}
      </div>
      {error && (
        <p className="vega-error" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}

function TestControl({
  testKey,
  label,
  testing,
  busy,
  result,
  onTest,
}: {
  testKey: string;
  label: string;
  testing: boolean;
  busy?: boolean;
  result?: VegaTestResult;
  onTest: () => void;
}) {
  const tone = result ? (result.ok ? "ok" : "error") : undefined;
  return (
    <span className="vega-test-inline">
      {result && (
        <span className="vega-status" data-tone={tone} data-test-result={testKey} role="status" aria-live="polite">
          {result.message}
        </span>
      )}
      <Btn
        variant="ghost"
        className="btn-sm"
        aria-label={label}
        disabled={testing || busy}
        onClick={onTest}
      >
        {testing ? "Testing…" : "Test"}
      </Btn>
    </span>
  );
}

function UnknownModel(id: string): VegaModel {
  return {
    id,
    name: id,
    kind: "chat",
    takes: ["text"],
    gives: ["text"],
    known: false,
    fits: [],
    suggested: [],
  };
}

function PickView({
  pick,
  services,
  modelsByService,
  empty,
}: {
  pick: VegaModelPick;
  services: VegaService[];
  modelsByService: Record<string, ServiceModels>;
  empty: string;
}) {
  if (!pick.model) return <span className="vega-picked vega-picked-empty">{empty}</span>;
  const service = services.find((item) => item.id === pick.service);
  const known = modelsByService[pick.service]?.models.find((model) => model.id === pick.model);
  const model = known ?? UnknownModel(pick.model);
  return (
    <>
      <span className="vega-picked">
        <ModelSymbols model={model} />
        <span className="vega-picked-name">{model.name}</span>
      </span>
      {service && <span className="vega-picked-service">{service.name}</span>}
    </>
  );
}

/** One service in the Services list, with its key editor and fetch state. */
function ServiceRow({
  service,
  keySaved,
  needsKey,
  models,
  error,
  keyFocus,
  onKeyFocused,
  onSaveKey,
  onCheckAgain,
  onRemove,
}: {
  service: VegaService;
  keySaved: boolean;
  needsKey: boolean;
  models?: ServiceModels;
  error?: string | null;
  keyFocus?: boolean;
  onKeyFocused?: () => void;
  onSaveKey: (serviceId: string, key: string, onSaved?: () => void) => Promise<void>;
  onCheckAgain: (serviceId: string) => void;
  onRemove: (service: VegaService) => Promise<void>;
}) {
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState("");
  const [busy, setBusy] = useState(false);
  const [keyError, setKeyError] = useState<string | null>(null);
  const keyInputRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (!keyFocus || !needsKey) return;
    if (!editing) {
      setDraft("");
      setKeyError(null);
      setEditing(true);
    }
  }, [keyFocus, needsKey, editing]);

  useEffect(() => {
    if (!keyFocus || !needsKey || !editing) return;
    keyInputRef.current?.focus();
    onKeyFocused?.();
  }, [keyFocus, needsKey, editing, onKeyFocused]);

  const host = vegaAddressHost(service.address) || service.address;
  const keyState = !needsKey ? "No key needed" : keySaved ? "Saved in your Keychain" : "Key missing";
  const keyAction = keySaved ? "Replace key" : "Add key";
  const modelText =
    models?.status === "ready"
      ? `${models.models.length} ${models.models.length === 1 ? "model" : "models"}`
      : models?.status === "loading"
        ? "Getting the models…"
        : null;

  const submitKey = async () => {
    const key = draft.trim();
    if (!key || busy) return;
    setBusy(true);
    setKeyError(null);
    try {
      await onSaveKey(service.id, key, () => setDraft(""));
      setDraft("");
      setEditing(false);
    } catch (reason) {
      setKeyError(failureText(reason, "The key could not be saved. Try again."));
    } finally {
      setBusy(false);
    }
  };

  const cancelEdit = () => {
    setDraft("");
    setKeyError(null);
    setEditing(false);
  };

  return (
    <div className="set-row vega-row vega-service-row" data-service-id={service.id}>
      <div className="set-row-txt">
        <b>{service.name}</b>
        <span className="vega-service-host mono">{host}</span>
        <div className="vega-service-meta">
          <span className="vega-key-state">{keyState}</span>
          {modelText && (
            <span className="vega-service-count" role={models?.status === "loading" ? "status" : undefined}>
              {modelText}
            </span>
          )}
        </div>
        {models?.status === "error" && models.error && (
          <div className="vega-service-error" role="alert">
            <span>{models.error}</span>
            <Btn
              variant="quiet"
              className="btn-sm"
              aria-label={`Try again for ${service.name}`}
              onClick={() => onCheckAgain(service.id)}
            >
              Try again
            </Btn>
          </div>
        )}
        {(error || keyError) && (
          <p className="vega-error" role="alert">
            {keyError ?? error}
          </p>
        )}
      </div>
      <div className="vega-control vega-service-actions">
        {needsKey && (
          <Btn
            variant="quiet"
            className="btn-sm"
            aria-label={`${keyAction} for ${service.name}`}
            disabled={busy}
            onClick={() => {
              setDraft("");
              setKeyError(null);
              setEditing(true);
            }}
          >
            {keyAction}
          </Btn>
        )}
        <Btn
          variant="quiet"
          className="btn-sm"
          aria-label={`Check again for ${service.name}`}
          disabled={busy || models?.status === "loading"}
          onClick={() => onCheckAgain(service.id)}
        >
          Check again
        </Btn>
        <Btn
          variant="ghost"
          className="btn-sm"
          aria-label={`Remove ${service.name}`}
          disabled={busy}
          onClick={() => void onRemove(service)}
        >
          Remove
        </Btn>
      </div>
      {editing && (
        <div className="vega-service-key">
          <div className="vega-key-edit">
            <input
              ref={keyInputRef}
              type="password"
              className="sched-input vega-input"
              aria-label={`Key for ${service.name}`}
              placeholder="Paste the key"
              value={draft}
              autoComplete="off"
              autoCapitalize="off"
              autoCorrect="off"
              spellCheck={false}
              maxLength={512}
              disabled={busy}
              onChange={(event) => setDraft(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === "Enter") {
                  event.preventDefault();
                  void submitKey();
                } else if (event.key === "Escape") {
                  cancelEdit();
                }
              }}
            />
            <Btn
              variant="quiet"
              className="btn-sm"
              aria-label={`Save key for ${service.name}`}
              disabled={busy || draft.trim() === ""}
              onClick={() => void submitKey()}
            >
              {busy ? "Saving…" : "Save key"}
            </Btn>
            <Btn variant="ghost" className="btn-sm" aria-label={`Cancel key for ${service.name}`} disabled={busy} onClick={cancelEdit}>
              Cancel
            </Btn>
          </div>
        </div>
      )}
    </div>
  );
}

/** Settings → Vega. The page works in the Mac app and in a browser preview. */
export function VegaSettings() {
  const vega = useVega();
  if (!vega.state) {
    return (
      <>
        <h1 className="set-h">Vega</h1>
        {vega.error ? (
          <>
            <p className="set-sub" role="alert">
              {vega.error}
            </p>
            <div className="set-actions">
              <Btn variant="quiet" onClick={() => void vega.reload()}>
                Try again
              </Btn>
            </div>
          </>
        ) : (
          <p className="set-sub" role="status">
            Loading Vega settings…
          </p>
        )}
      </>
    );
  }
  return <VegaSettingsBody vega={vega} state={vega.state} />;
}

function VegaSettingsBody({ vega, state }: { vega: VegaApi; state: VegaState }) {
  const { publish, test, modelsByService, refreshModels, show, forget } = vega;
  const { settings } = state;
  const agent = vegaAgentChoice(settings);
  const confirm = vegaConfirmChoice(settings);

  const [errors, setErrors] = useState<Partial<Record<ErrorKey, string>>>({});
  const [serviceErrors, setServiceErrors] = useState<Record<string, string>>({});
  const [testingJob, setTestingJob] = useState<ResultKey | null>(null);
  const [results, setResults] = useState<Partial<Record<ResultKey, VegaTestResult>>>({});
  const resultVersionRef = useRef<Partial<Record<ResultKey, number>>>({});
  const [autoPicked, setAutoPicked] = useState<Partial<Record<VegaJob, VegaModelPick>>>({});
  const [focusSearchKey, setFocusSearchKey] = useState(false);
  const [keyFocus, setKeyFocus] = useState<string | null>(null);
  const [agentBusy, setAgentBusy] = useState(false);
  const [confirmBusy, setConfirmBusy] = useState(false);
  const [picker, setPicker] = useState<{ job: VegaJob; opener: HTMLElement | null } | null>(null);

  const [addOpen, setAddOpen] = useState(false);
  const [addChoice, setAddChoice] = useState<AddChoice>("openai");
  const [addKey, setAddKey] = useState("");
  const addKeyOrigin = useRef("");
  const [addLocalAddress, setAddLocalAddress] = useState(VEGA_PRESET_BY_ID.local.address);
  const [addOtherName, setAddOtherName] = useState("");
  const [addOtherAddress, setAddOtherAddress] = useState("");
  const [addOtherFormat, setAddOtherFormat] = useState<VegaFormat>("openai");
  const [addBusy, setAddBusy] = useState(false);
  const [addError, setAddError] = useState<string | null>(null);

  const [howBusy, setHowBusy] = useState(false);

  const clearError = (section: ErrorKey) =>
    setErrors((previous) => {
      if (!(section in previous)) return previous;
      const next = { ...previous };
      delete next[section];
      return next;
    });

  const clearResult = (key: ResultKey) => {
    resultVersionRef.current[key] = (resultVersionRef.current[key] ?? 0) + 1;
    setResults((previous) => {
      if (!(key in previous)) return previous;
      const next = { ...previous };
      delete next[key];
      return next;
    });
  };

  const clearResultsForPicks = (serviceId: string) => {
    const affected: ResultKey[] = [];
    if (settings.brain.service === serviceId) affected.push("brain");
    if (settings.hearing.pick.service === serviceId) affected.push("hearing");
    if (settings.speaking.pick.service === serviceId) affected.push("speaking");
    if (settings.live.pick.service === serviceId) affected.push("live");
    for (const key of affected) clearResult(key);
  };

  const savePatch = async (
    section: ErrorKey,
    build: (current: VegaSettingsData) => VegaSettingsPatch,
  ): Promise<boolean> => {
    clearError(section);
    try {
      await publish(build);
      return true;
    } catch (reason) {
      setErrors((previous) => ({
        ...previous,
        [section]: failureText(reason, "That was not saved. Try again."),
      }));
      return false;
    }
  };

  const runTest = async (key: ResultKey) => {
    if (testingJob) return;
    clearResult(key);
    const version = resultVersionRef.current[key] ?? 0;
    setTestingJob(key);
    try {
      const reply = await test(key);
      if ((resultVersionRef.current[key] ?? 0) === version) {
        setResults((previous) => ({ ...previous, [key]: reply }));
      }
    } catch (reason) {
      if ((resultVersionRef.current[key] ?? 0) === version) {
        setResults((previous) => ({
          ...previous,
          [key]: { ok: false, message: failureText(reason, "The test did not work. Try again.") },
        }));
      }
    } finally {
      setTestingJob(null);
    }
  };

  const missing = vegaNextStep(state);
  const needsBrain = settings.services.length > 0 && (!settings.brain.service || !settings.brain.model.trim());

  const openVega = async () => {
    clearError("top");
    try {
      await show();
    } catch (reason) {
      setErrors((previous) => ({ ...previous, top: failureText(reason, "Vega did not open. Try again.") }));
    }
  };

  const saveKeyFor = async (serviceId: string, key: string, onSaved?: () => void) => {
    await vega.setKey(serviceId, key, onSaved);
    clearResultsForPicks(serviceId);
  };

  const removeService = async (service: VegaService) => {
    const approved = await confirmActionDialog({
      title: `Remove ${service.name}?`,
      body: "Its key is deleted from this Mac, and Vega stops using its models.",
      confirmLabel: "Remove",
      cancelLabel: "Cancel",
    });
    if (!approved) return;
    const affected: ResultKey[] = [];
    if (settings.brain.service === service.id) affected.push("brain");
    if (settings.hearing.pick.service === service.id) affected.push("hearing");
    if (settings.speaking.pick.service === service.id) affected.push("speaking");
    if (settings.live.pick.service === service.id) affected.push("live");
    try {
      await vega.removeService(service.id);
      for (const key of affected) clearResult(key);
      setServiceErrors((previous) => {
        if (!(service.id in previous)) return previous;
        const next = { ...previous };
        delete next[service.id];
        return next;
      });
      setAutoPicked((previous) => {
        let changed = false;
        const next = { ...previous };
        for (const job of Object.keys(next) as VegaJob[]) {
          if (next[job]?.service === service.id) {
            delete next[job];
            changed = true;
          }
        }
        return changed ? next : previous;
      });
    } catch (reason) {
      setServiceErrors((previous) => ({
        ...previous,
        [service.id]: failureText(reason, "The service could not be removed. Try again."),
      }));
    }
  };

  const chooseAdd = (choice: AddChoice) => {
    setAddChoice(choice);
    setAddError(null);
    // A key belongs to the service it was typed for: it must never be saved for another one.
    if (choice !== addChoice) setAddKey("");
  };

  const closeAddForm = () => {
    setAddOpen(false);
    setAddKey("");
    setAddOtherName("");
    setAddOtherAddress("");
    setAddOtherFormat("openai");
    setAddLocalAddress(VEGA_PRESET_BY_ID.local.address);
    setAddError(null);
    setAddBusy(false);
  };

  const submitAdd = async () => {
    if (addBusy) return;
    let payload: VegaAddServiceInput;
    if (addChoice === "local") {
      const preset = VEGA_PRESET_BY_ID.local;
      payload = { name: preset.name, format: preset.format, address: addLocalAddress.trim(), key: "" };
    } else if (addChoice === "other") {
      payload = {
        name: addOtherName.trim(),
        format: addOtherFormat,
        address: addOtherAddress.trim(),
        key: addKey.trim(),
      };
    } else {
      const preset = VEGA_PRESET_BY_ID[addChoice];
      payload = { name: preset.name, format: preset.format, address: preset.address, key: addKey.trim() };
    }
    setAddBusy(true);
    setAddError(null);
    try {
      const added = await vega.addService(payload, () => setAddKey(""));
      setAddKey("");
      setAddOpen(false);
      setAddBusy(false);
      setAddError(null);
      setAddOtherName("");
      setAddOtherAddress("");
      setAddOtherFormat("openai");
      setAddLocalAddress(VEGA_PRESET_BY_ID.local.address);
      const suggestion = added.models.models.find((model) => model.suggested.includes("brain"));
      if (suggestion && !added.state.settings.brain.model.trim()) {
        const ok = await savePatch("brain", () => ({
          brain: { service: added.added, model: suggestion.id },
        }));
        if (ok) setAutoPicked((previous) => ({ ...previous, brain: { service: added.added, model: suggestion.id } }));
      }
    } catch (reason) {
      setAddError(failureText(reason, "The service could not be added. Try again."));
      setAddBusy(false);
    }
  };

  const chooseFromPicker = async (job: VegaJob, service: string, model: string): Promise<boolean> => {
    clearResult(job);
    const ok = await savePatch(job, (current) => {
      switch (job) {
        case "brain":
          return { brain: { service, model } };
        case "hearing":
          return { hearing: { ...current.hearing, how: "service", pick: { service, model } } };
        case "speaking":
          return { speaking: { ...current.speaking, how: "service", pick: { service, model } } };
        case "live":
          return { live: { ...current.live, on: true, pick: { service, model } } };
      }
    });
    if (ok) {
      setPicker(null);
      setAutoPicked((previous) => {
        if (!(job in previous)) return previous;
        const next = { ...previous };
        delete next[job];
        return next;
      });
    }
    return ok;
  };

  const openPicker = (job: VegaJob, opener: HTMLElement | null) => {
    clearError(job);
    setPicker({ job, opener });
  };

  const forgetTasks = async () => {
    if (howBusy) return;
    clearError("how");
    const approved = await confirmActionDialog({
      title: "Forget how tasks were done?",
      body: "Vega forgets how it did tasks on this Mac and the routines you taught it, like gaming mode. Your settings and keys stay.",
      confirmLabel: "Forget all",
      cancelLabel: "Cancel",
    });
    if (!approved) return;
    setHowBusy(true);
    try {
      await forget();
      toast.ok("Tasks forgotten", "Vega will learn them again as you work.");
    } catch (reason) {
      setErrors((previous) => ({
        ...previous,
        how: failureText(reason, "That did not work. Try again."),
      }));
    } finally {
      setHowBusy(false);
    }
  };

  const pickIsEmpty = (pick: VegaModelPick) =>
    !pick.model.trim() || !settings.services.some((service) => service.id === pick.service);

  /** The suggested model of an added service for this job, or a fitting one. */
  const pickForJob = (job: VegaJob): VegaModelPick | null => {
    for (const service of settings.services) {
      const models = modelsByService[service.id]?.models ?? [];
      const suggested = models.find(
        (model) => model.kind !== "other" && model.fits.includes(job) && model.suggested.includes(job),
      );
      if (suggested) return { service: service.id, model: suggested.id };
    }
    for (const service of settings.services) {
      const fitting = (modelsByService[service.id]?.models ?? [])
        .filter((model) => model.kind !== "other" && model.fits.includes(job))
        .sort((a, b) => compareModelNames(a.name, b.name))[0];
      if (fitting) return { service: service.id, model: fitting.id };
    }
    return null;
  };

  const emptyPickText = (job: VegaJob): string => {
    if (settings.services.length === 0) return job === "brain" ? "No model yet" : "No added service has a fitting model.";
    const lists = settings.services.map((service) => modelsByService[service.id]);
    if (lists.some((list) => list?.status === "loading")) return "No model yet";
    const fits = lists.some((list) =>
      (list?.models ?? []).some((model) => model.kind !== "other" && model.fits.includes(job)),
    );
    return fits ? "No model yet" : "No added service has a fitting model.";
  };

  const showAutoPicked = (job: VegaJob): boolean => {
    const picked = autoPicked[job];
    if (!picked) return false;
    switch (job) {
      case "brain":
        return settings.brain.service === picked.service && settings.brain.model === picked.model;
      case "hearing":
        return (
          settings.hearing.how === "service" &&
          settings.hearing.pick.service === picked.service &&
          settings.hearing.pick.model === picked.model
        );
      case "speaking":
        return (
          settings.speaking.how === "service" &&
          settings.speaking.pick.service === picked.service &&
          settings.speaking.pick.model === picked.model
        );
      case "live":
        return (
          settings.live.on &&
          settings.live.pick.service === picked.service &&
          settings.live.pick.model === picked.model
        );
    }
  };

  const changeHearing = (choice: "This Mac" | "A model") => {
    clearResult("hearing");
    const asModel = choice === "A model";
    const picked = asModel && pickIsEmpty(settings.hearing.pick) ? pickForJob("hearing") : null;
    void (async () => {
      const ok = await savePatch("hearing", (current) => ({
        hearing: { ...current.hearing, how: asModel ? "service" : "mac", ...(picked ? { pick: picked } : {}) },
      }));
      if (ok && picked) setAutoPicked((previous) => ({ ...previous, hearing: picked }));
    })();
  };

  const changeSpeaking = (choice: "Off" | "A voice of this Mac" | "A model") => {
    clearResult("speaking");
    const asModel = choice === "A model";
    const picked = asModel && pickIsEmpty(settings.speaking.pick) ? pickForJob("speaking") : null;
    void (async () => {
      const ok = await savePatch("speaking", (current) => ({
        speaking: {
          ...current.speaking,
          how: asModel ? "service" : choice === "A voice of this Mac" ? "mac" : "off",
          ...(picked ? { pick: picked } : {}),
        },
      }));
      if (ok && picked) setAutoPicked((previous) => ({ ...previous, speaking: picked }));
    })();
  };

  const changeLive = (choice: "Off" | "On") => {
    clearResult("live");
    const on = choice === "On";
    const picked = on && pickIsEmpty(settings.live.pick) ? pickForJob("live") : null;
    void (async () => {
      const ok = await savePatch("live", (current) => ({
        live: { ...current.live, on, ...(picked ? { pick: picked } : {}) },
      }));
      if (ok && picked) setAutoPicked((previous) => ({ ...previous, live: picked }));
    })();
  };

  const changeAgent = async (choice: VegaAgent) => {
    if (agentBusy || choice === agent) return;
    setAgentBusy(true);
    try {
      await savePatch("agent", () => ({ agent: choice }));
    } finally {
      setAgentBusy(false);
    }
  };

  const changeConfirm = async (choice: VegaConfirm) => {
    if (confirmBusy || choice === confirm) return;
    setConfirmBusy(true);
    try {
      await savePatch("confirm", () => ({ confirm: choice }));
    } finally {
      setConfirmBusy(false);
    }
  };

  const liveService = settings.services.find((service) => service.id === settings.live.pick.service);
  const liveKind = settings.live.pick.service ? state.live?.[settings.live.pick.service] : undefined;
  const brainService = settings.services.find((service) => service.id === settings.brain.service);
  const keyMissing = (service: VegaService | undefined) =>
    Boolean(service && state.needsKey[service.id] !== false && !state.keys[service.id]);

  const agentHint: AgentHintData | null = (() => {
    if (!settings.live.on) {
      return {
        kind: "live-off",
        text: "Live conversation is off. Turn it on for this way to work.",
        action: { label: "Turn on live conversation", run: () => changeLive("On") },
      };
    }
    if (pickIsEmpty(settings.live.pick)) {
      if (settings.services.length === 0) {
        return {
          kind: "live-model",
          text: "No Google live model is picked yet. Add a service first.",
          action: { label: "Add a service", run: () => setAddOpen(true) },
        };
      }
      return {
        kind: "live-model",
        text: "No Google live model is picked yet.",
        action: { label: "Choose a live model", run: (opener) => openPicker("live", opener) },
      };
    }
    if (liveKind === "openai") {
      return {
        kind: "openai",
        text: "This choice works with Google's live voice. With the OpenAI voice you picked, the assistant does the work on the PC.",
        action: { label: "Choose a Google live model", run: (opener) => openPicker("live", opener) },
      };
    }
    if (liveKind !== "gemini") {
      return {
        kind: "not-google",
        text: "This choice works with Google's live voice. Pick a live model from a Google service.",
        action: { label: "Choose a Google live model", run: (opener) => openPicker("live", opener) },
      };
    }
    if (keyMissing(liveService)) {
      const name = liveService!.name;
      return {
        kind: "live-key",
        text: `There is no key saved for ${name} yet.`,
        action: { label: `Add the key for ${name}`, run: () => setKeyFocus(liveService!.id) },
      };
    }
    if (agent === "both" && pickIsEmpty(settings.brain)) {
      return {
        kind: "assistant-model",
        text: "No assistant model is picked yet.",
        action: { label: "Choose an assistant model", run: (opener) => openPicker("brain", opener) },
      };
    }
    if (agent === "both" && keyMissing(brainService)) {
      const name = brainService!.name;
      return {
        kind: "assistant-key",
        text: `There is no key saved for ${name} yet.`,
        action: { label: `Add the key for ${name}`, run: () => setKeyFocus(brainService!.id) },
      };
    }
    return null;
  })();

  const liveCompany =
    state.live[settings.live.pick.service] === "gemini"
      ? "Google"
      : state.live[settings.live.pick.service] === "openai"
        ? "OpenAI"
        : null;
  const hearingService = settings.services.find((service) => service.id === settings.hearing.pick.service);
  const speakingService = settings.services.find((service) => service.id === settings.speaking.pick.service);
  const showSearchKey = settings.search || Boolean(state.keys.search);

  return (
    <div className="vega-settings">
      <h1 className="sr-only">Vega</h1>
      <div className="vega-head">
        <p className="set-sub vega-lead">
          Vega uses your cloud PC for you. Type or say what you want, and watch it happen.
        </p>
        <div className="vega-head-side">
          <div className="vega-use">
            <span className="vega-use-text">Use Vega</span>
            <Toggle
              checked={settings.enabled}
              onChange={(checked) => void savePatch("top", () => ({ enabled: checked }))}
              label="Use Vega"
            />
          </div>
          {state.ready && (
            <Btn
              variant="primary"
              className="btn-sm vega-open"
              aria-label={`Open Vega, ${state.shortcut}`}
              onClick={() => void openVega()}
            >
              Open Vega <KeyCap>{state.shortcut}</KeyCap>
            </Btn>
          )}
        </div>
      </div>
      <section className="vega-section vega-agent-section" aria-labelledby="vega-agent-title">
        <h2 id="vega-agent-title" className="vega-title">
          Who does the work
        </h2>
        <ChoiceCards
          labelledBy="vega-agent-title"
          options={AGENT_OPTIONS}
          value={agent}
          busy={agentBusy}
          onChoose={(choice) => void changeAgent(choice)}
        />
        {agentBusy && (
          <p className="vega-agent-saving" role="status">
            Saving…
          </p>
        )}
        {errors.agent && (
          <p className="vega-error" role="alert">
            {errors.agent}
          </p>
        )}
        {agentHint && !(confirm === "voice" && agentHint.kind === "live-off") && <AgentHintLine hint={agentHint} />}
        <p className="vega-agent-always">What you type to Vega always goes to the assistant.</p>
      </section>
      <section className="vega-section vega-agent-section" aria-labelledby="vega-confirm-title">
        <h2 id="vega-confirm-title" className="vega-title">
          How Vega asks
        </h2>
        <ChoiceCards
          labelledBy="vega-confirm-title"
          options={CONFIRM_OPTIONS}
          value={confirm}
          busy={confirmBusy}
          onChoose={(choice) => void changeConfirm(choice)}
        />
        {confirmBusy && (
          <p className="vega-agent-saving" role="status">
            Saving…
          </p>
        )}
        {errors.confirm && (
          <p className="vega-error" role="alert">
            {errors.confirm}
          </p>
        )}
        {confirm === "voice" && agentHint?.kind === "live-off" && <AgentHintLine hint={agentHint} />}
        {confirm === "voice" && (
          <p className="vega-agent-always vega-confirm-note">
            Anyone the microphone hears can say yes, so use it when you are alone or wear a headset. Paying needs more
            than a yes: say &apos;yes, buy it&apos;. What you type is still confirmed with a click.
          </p>
        )}
      </section>
      {!state.ready && (
        <p className="set-sub vega-start">
          First, add a service and its key. Then pick a main model. Then turn on Use Vega.
        </p>
      )}
      {missing && (
        <div className="vega-missing" role="status" aria-live="polite">
          <span>{missing}</span>
          {needsBrain && (
            <Btn variant="quiet" className="btn-sm" onClick={(event) => openPicker("brain", event.currentTarget)}>
              Choose a main model
            </Btn>
          )}
        </div>
      )}
      {errors.top && (
        <p className="vega-error" role="alert">
          {errors.top}
        </p>
      )}

      {/* — Services — */}
      <section className="vega-section" aria-labelledby="vega-services-title">
        <h2 id="vega-services-title" className="vega-title">
          Services
        </h2>
        <p className="set-sub vega-section-note">
          Where Vega&apos;s AI models come from. Add a service you have an account with, and paste its key. A key is a
          long password from that service&apos;s website; it is kept in this Mac&apos;s Keychain.
        </p>
        <div className="set-group vega-group vega-services">
          {settings.services.length === 0 && !addOpen && (
            <p className="vega-empty">No services yet. Add one first: it is where Vega&apos;s models come from.</p>
          )}
          {settings.services.map((service) => (
            <ServiceRow
              key={service.id}
              service={service}
              keySaved={Boolean(state.keys[service.id])}
              needsKey={Boolean(state.needsKey[service.id])}
              models={modelsByService[service.id]}
              error={serviceErrors[service.id]}
              keyFocus={keyFocus === service.id}
              onKeyFocused={() => setKeyFocus(null)}
              onSaveKey={saveKeyFor}
              onCheckAgain={(id) => void refreshModels(id)}
              onRemove={removeService}
            />
          ))}
          {!addOpen ? (
            <div className="vega-add-row">
              <Btn variant="quiet" className="btn-sm" onClick={() => setAddOpen(true)}>
                Add a service
              </Btn>
            </div>
          ) : (
            <div className="vega-addform" role="group" aria-label="Add a service">
              <div className="vega-choices" role="radiogroup" aria-label="Service to add">
                {ADD_CHOICES.map((choice) => (
                  <button
                    key={choice.id}
                    type="button"
                    role="radio"
                    aria-checked={addChoice === choice.id}
                    className={addChoice === choice.id ? "vega-choice vega-choice-on" : "vega-choice"}
                    onClick={() => chooseAdd(choice.id)}
                  >
                    {choice.label}
                  </button>
                ))}
              </div>

              {addChoice === "other" && (
                <div className="vega-add-fields">
                  <label className="vega-field">
                    <span>Name</span>
                    <input
                      type="text"
                      className="sched-input vega-add-input"
                      aria-label="Name"
                      placeholder="For example My service"
                      value={addOtherName}
                      maxLength={40}
                      autoComplete="off"
                      autoCapitalize="off"
                      autoCorrect="off"
                      spellCheck={false}
                      onChange={(event) => setAddOtherName(event.target.value)}
                    />
                  </label>
                  <label className="vega-field">
                    <span>Base URL</span>
                    <input
                      type="url"
                      className="sched-input vega-add-input"
                      aria-label="Base URL"
                      placeholder="https://api.example.com/v1"
                      value={addOtherAddress}
                      maxLength={300}
                      autoComplete="off"
                      autoCapitalize="off"
                      autoCorrect="off"
                      spellCheck={false}
                      onChange={(event) => {
                        const address = event.target.value;
                        // A key belongs to the server it was entered for.
                        // One entered first goes with the first whole address, which may still grow while it is typed.
                        const origin = addKeyOrigin.current || (address.startsWith(addOtherAddress) ? "" : serviceOrigin(addOtherAddress));
                        if (addKey && origin && serviceOrigin(address) !== origin) setAddKey("");
                        setAddOtherAddress(address);
                      }}
                      onBlur={() => {
                        // The key came first: from here on it belongs to this address.
                        if (addKey && !addKeyOrigin.current) addKeyOrigin.current = serviceOrigin(addOtherAddress);
                      }}
                    />
                  </label>
                  <div className="vega-field">
                    <span>Style</span>
                    <Seg
                      options={["OpenAI", "Anthropic"] as const}
                      value={addOtherFormat === "anthropic" ? "Anthropic" : "OpenAI"}
                      ariaLabel="Style"
                      onChange={(choice) => setAddOtherFormat(choice === "Anthropic" ? "anthropic" : "openai")}
                    />
                    <span className="vega-field-note">Most services use OpenAI&apos;s style.</span>
                  </div>
                </div>
              )}

              {addChoice === "local" && (
                <div className="vega-add-fields">
                  <label className="vega-field">
                    <span>Address</span>
                    <input
                      type="url"
                      className="sched-input vega-add-input"
                      aria-label="Address"
                      placeholder={VEGA_PRESET_BY_ID.local.address}
                      value={addLocalAddress}
                      maxLength={300}
                      autoComplete="off"
                      autoCapitalize="off"
                      autoCorrect="off"
                      spellCheck={false}
                      onChange={(event) => setAddLocalAddress(event.target.value)}
                    />
                  </label>
                  <p className="vega-field-note">No key is needed for a model on this Mac.</p>
                </div>
              )}

              {addChoice !== "local" && (
                <div className="vega-add-fields">
                  <label className="vega-field">
                    <span>Key</span>
                    <input
                      type="password"
                      className="sched-input vega-add-input"
                      aria-label="Key"
                      placeholder="Paste the key"
                      value={addKey}
                      maxLength={512}
                      autoComplete="off"
                      autoCapitalize="off"
                      autoCorrect="off"
                      spellCheck={false}
                      disabled={addBusy}
                      onChange={(event) => {
                        addKeyOrigin.current = addChoice === "other" ? serviceOrigin(addOtherAddress) : "";
                        setAddKey(event.target.value);
                      }}
                      onKeyDown={(event) => {
                        if (event.key === "Enter") {
                          event.preventDefault();
                          void submitAdd();
                        }
                      }}
                    />
                  </label>
                  <p className="vega-field-note">
                    A long password from your account on that service&apos;s website. It stays on this Mac.
                  </p>
                </div>
              )}

              <div className="vega-add-actions">
                <Btn variant="primary" className="btn-sm" disabled={addBusy} onClick={() => void submitAdd()}>
                  Add
                </Btn>
                <Btn variant="ghost" className="btn-sm" disabled={addBusy} onClick={closeAddForm}>
                  Cancel
                </Btn>
              </div>
              {addBusy && (
                <p className="vega-add-status" role="status">
                  Getting the models…
                </p>
              )}
              {addError && (
                <p className="vega-error" role="alert">
                  {addError}
                </p>
              )}
            </div>
          )}
        </div>
      </section>

      {/* — Models — */}
      <section className="vega-section" aria-labelledby="vega-models-title">
        <h2 id="vega-models-title" className="vega-title">
          Models
        </h2>
        <p className="set-sub vega-section-note">
          {agent === "live"
            ? "The main model answers what you type to Vega. The others are optional, for talking to Vega instead of typing."
            : "The main model does the long, hard jobs the live voice hands over. The others are optional, for talking to Vega instead of typing."}
        </p>
        <div className="set-group vega-group">
          <div className="set-row vega-row vega-job" data-job="brain" data-next={needsBrain || undefined}>
            <div className="set-row-txt">
              <b>
                Main model <span className="vega-tag">Needed</span>
              </b>
              <span>
                {agent === "live"
                  ? "Used for what you type to Vega. Looks at your PC and decides each step."
                  : "Your assistant. Looks at your PC and decides each step."}
              </span>
              {showAutoPicked("brain") && <span className="vega-picked-note">Picked for you. Change it any time.</span>}
            </div>
            <div className="vega-control vega-job-ctl">
              <PickView
                pick={settings.brain}
                services={settings.services}
                modelsByService={modelsByService}
                empty={emptyPickText("brain")}
              />
              <Btn
                variant="quiet"
                className="btn-sm"
                aria-label={settings.brain.model ? "Change main model" : "Choose main model"}
                onClick={(event) => openPicker("brain", event.currentTarget)}
              >
                {settings.brain.model ? "Change" : "Choose"}
              </Btn>
              <TestControl
                testKey="brain"
                label="Test the main model"
                testing={testingJob === "brain"}
                busy={testingJob !== null}
                result={results.brain}
                onTest={() => void runTest("brain")}
              />
            </div>
            {errors.brain && (
              <p className="vega-error" role="alert">
                {errors.brain}
              </p>
            )}
          </div>

          <div className="set-row vega-row vega-job" data-job="hearing">
            <div className="set-row-txt">
              <b>Listening</b>
              <span>Turns your words into text.</span>
              {showAutoPicked("hearing") && (
                <span className="vega-picked-note">Picked for you. Change it any time.</span>
              )}
            </div>
            <div className="vega-control">
              <Seg
                options={["This Mac", "A model"] as const}
                value={settings.hearing.how === "service" ? "A model" : "This Mac"}
                ariaLabel="Listening"
                onChange={changeHearing}
              />
            </div>
            {settings.hearing.how === "service" && (
              <div className="vega-job-sub">
                <div className="vega-control vega-job-ctl">
                  <PickView
                    pick={settings.hearing.pick}
                    services={settings.services}
                    modelsByService={modelsByService}
                    empty={emptyPickText("hearing")}
                  />
                  <Btn
                    variant="quiet"
                    className="btn-sm"
                    aria-label={settings.hearing.pick.model ? "Change listening model" : "Choose listening model"}
                    onClick={(event) => openPicker("hearing", event.currentTarget)}
                  >
                    {settings.hearing.pick.model ? "Change" : "Choose"}
                  </Btn>
                  <TestControl
                    testKey="hearing"
                    label="Test listening"
                    testing={testingJob === "hearing"}
                    busy={testingJob !== null}
                    result={results.hearing}
                    onTest={() => void runTest("hearing")}
                  />
                </div>
                {hearingService && (
                  <p className="set-sub vega-job-note">Sound goes to {hearingService.name} while this is used.</p>
                )}
              </div>
            )}
            {errors.hearing && (
              <p className="vega-error" role="alert">
                {errors.hearing}
              </p>
            )}
          </div>

          <div className="set-row vega-row vega-job" data-job="speaking">
            <div className="set-row-txt">
              <b>Answers aloud</b>
              <span>Reads answers to you.</span>
              {showAutoPicked("speaking") && (
                <span className="vega-picked-note">Picked for you. Change it any time.</span>
              )}
            </div>
            <div className="vega-control">
              <Seg
                options={["Off", "A voice of this Mac", "A model"] as const}
                value={
                  settings.speaking.how === "service"
                    ? "A model"
                    : settings.speaking.how === "mac"
                      ? "A voice of this Mac"
                      : "Off"
                }
                ariaLabel="Answers aloud"
                onChange={changeSpeaking}
              />
            </div>
            {settings.speaking.how === "service" && (
              <div className="vega-job-sub">
                <div className="vega-control vega-job-ctl">
                  <PickView
                    pick={settings.speaking.pick}
                    services={settings.services}
                    modelsByService={modelsByService}
                    empty={emptyPickText("speaking")}
                  />
                  <Btn
                    variant="quiet"
                    className="btn-sm"
                    aria-label={settings.speaking.pick.model ? "Change speaking model" : "Choose speaking model"}
                    onClick={(event) => openPicker("speaking", event.currentTarget)}
                  >
                    {settings.speaking.pick.model ? "Change" : "Choose"}
                  </Btn>
                  <TestControl
                    testKey="speaking"
                    label="Test answers aloud"
                    testing={testingJob === "speaking"}
                    busy={testingJob !== null}
                    result={results.speaking}
                    onTest={() => void runTest("speaking")}
                  />
                  <TextField
                    label="Voice name"
                    value={settings.speaking.speaker}
                    placeholder="Usual voice"
                    onCommit={(value) =>
                      savePatch("speaking", (current) => ({
                        speaking: { ...current.speaking, speaker: value },
                      }))
                    }
                  />
                </div>
                {speakingService && (
                  <p className="set-sub vega-job-note">Sound goes to {speakingService.name} while this is used.</p>
                )}
              </div>
            )}
            {errors.speaking && (
              <p className="vega-error" role="alert">
                {errors.speaking}
              </p>
            )}
          </div>

          <div className="set-row vega-row vega-job" data-job="live">
            <div className="set-row-txt">
              <b>Live conversation</b>
              <span>Talk with Vega like on a call.</span>
              {showAutoPicked("live") && (
                <span className="vega-picked-note">Picked for you. Change it any time.</span>
              )}
            </div>
            <div className="vega-control">
              <Seg
                options={["Off", "On"] as const}
                value={settings.live.on ? "On" : "Off"}
                ariaLabel="Live conversation"
                onChange={changeLive}
              />
            </div>
            {settings.live.on && (
              <div className="vega-job-sub">
                <div className="vega-control vega-job-ctl">
                  <PickView
                    pick={settings.live.pick}
                    services={settings.services}
                    modelsByService={modelsByService}
                    empty={emptyPickText("live")}
                  />
                  <Btn
                    variant="quiet"
                    className="btn-sm"
                    aria-label={settings.live.pick.model ? "Change live model" : "Choose live model"}
                    onClick={(event) => openPicker("live", event.currentTarget)}
                  >
                    {settings.live.pick.model ? "Change" : "Choose"}
                  </Btn>
                  <TestControl
                    testKey="live"
                    label="Test live conversation"
                    testing={testingJob === "live"}
                    busy={testingJob !== null}
                    result={results.live}
                    onTest={() => void runTest("live")}
                  />
                  <TextField
                    label="Live voice name"
                    value={settings.live.speaker}
                    placeholder="Usual voice"
                    onCommit={(value) =>
                      savePatch("live", (current) => ({
                        live: { ...current.live, speaker: value },
                      }))
                    }
                  />
                </div>
                {liveCompany && (
                  <p className="set-sub vega-job-note">
                    Sound from the microphone goes to {liveCompany} while you talk.
                  </p>
                )}
              </div>
            )}
            {errors.live && (
              <p className="vega-error" role="alert">
                {errors.live}
              </p>
            )}
          </div>
        </div>
      </section>

      {/* — Web search — */}
      <section className="vega-section" aria-labelledby="vega-search-title">
        <h2 id="vega-search-title" className="vega-title">
          Web search <span className="vega-tag">Optional</span>
        </h2>
        <div className="set-group vega-group">
          <Row title="Web search" note="Lets Vega look things up on the web for you.">
            <Toggle
              checked={settings.search}
              onChange={(checked) => {
                if (checked && !state.keys.search) setFocusSearchKey(true);
                void savePatch("search", () => ({ search: checked }));
              }}
              label="Web search"
            />
          </Row>
          {errors.search && (
            <p className="vega-error" role="alert">
              {errors.search}
            </p>
          )}
          {showSearchKey && (
            <>
              <Row title="TinyFish key" note="Kept in this Mac's Keychain, never shown again.">
                <SearchKeyField
                  saved={Boolean(state.keys.search)}
                  focus={focusSearchKey}
                  onFocused={() => setFocusSearchKey(false)}
                  onSave={async (key) => {
                    await vega.setKey("search", key);
                    clearResult("search");
                  }}
                  onRemove={async () => {
                    await vega.removeKey("search");
                    clearResult("search");
                  }}
                />
              </Row>
              <div className="vega-test">
                <div className="vega-test-copy">
                  <b>Test</b>
                  <span className="vega-test-line">
                    {results.search && (
                      <span
                        className="vega-status"
                        data-tone={results.search.ok ? "ok" : "error"}
                        data-test-result="search"
                        role="status"
                        aria-live="polite"
                      >
                        {results.search.message}
                      </span>
                    )}
                    <Btn
                      variant="ghost"
                      className="btn-sm"
                      aria-label="Test web search"
                      disabled={testingJob !== null}
                      onClick={() => void runTest("search")}
                    >
                      {testingJob === "search" ? "Testing…" : "Test"}
                    </Btn>
                  </span>
                </div>
              </div>
            </>
          )}
        </div>
      </section>

      {/* — How it works — */}
      <section className="vega-section" aria-labelledby="vega-how-title">
        <h2 id="vega-how-title" className="vega-title">
          How it works
        </h2>
        <div className="set-group vega-group">
          <Row title="Ask before every step" note="Vega asks you before each thing it does on your PC.">
            <Toggle
              checked={settings.everyStep}
              onChange={(checked) => void savePatch("how", () => ({ everyStep: checked }))}
              label="Ask before every step"
            />
          </Row>
          <Row
            title="Watch the screen live"
            note="During a talk, Vega notices by herself when something opens or finishes. Pictures go to your voice service only when something changes."
          >
            <Toggle
              checked={settings.watchesLive !== false}
              onChange={(checked) => void savePatch("how", () => ({ watchesLive: checked }))}
              label="Watch the screen live"
            />
          </Row>
          <Row title="Remember how tasks were done" note="Kept on this Mac, to make the next time faster.">
            <Toggle
              checked={settings.remembers}
              onChange={(checked) => void savePatch("how", () => ({ remembers: checked }))}
              label="Remember how tasks were done"
            />
          </Row>
          <Row
            title="Remembered tasks"
            note="What Vega learned from past tasks on this Mac, and the routines you taught it, like gaming mode."
          >
            <Btn variant="ghost" className="btn-sm" disabled={howBusy} onClick={() => void forgetTasks()}>
              {howBusy ? "Forgetting…" : "Forget all"}
            </Btn>
          </Row>
          {errors.how && (
            <p className="vega-error" role="alert">
              {errors.how}
            </p>
          )}
        </div>
        <p className="set-sub vega-privacy">
          Pictures of the PC&apos;s screen go to the service you choose while Vega works. With live talk, pictures of
          the PC&apos;s screen and your voice go to the live voice&apos;s company while you talk. With a
          free Google key, Google may use them to improve its products. Keys stay in this Mac&apos;s Keychain. Vega asks before anything that costs
          money, deletes or sends something.
        </p>
      </section>

      {picker && (
        <ModelPicker
          job={picker.job}
          jobTitle={JOB_TITLE[picker.job]}
          note={picker.job === "brain" && agent === "live" ? "Used for what you type to Vega." : undefined}
          services={settings.services}
          modelsByService={modelsByService}
          current={
            picker.job === "brain"
              ? settings.brain
              : picker.job === "hearing"
                ? settings.hearing.pick
                : picker.job === "speaking"
                  ? settings.speaking.pick
                  : settings.live.pick
          }
          opener={picker.opener}
          onClose={() => setPicker(null)}
          onPick={(service, model) => chooseFromPicker(picker.job, service, model)}
          onCheckAgain={(id) => void refreshModels(id)}
          saveError={errors[picker.job] ?? null}
        />
      )}
    </div>
  );
}
