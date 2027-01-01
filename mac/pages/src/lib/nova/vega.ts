"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  BridgeMethods,
  isNovaBridge,
  type NovaBridge,
  type VegaAddServiceInput,
  type VegaAsk,
  type VegaAddServiceResult,
  type VegaJob,
  type VegaModel,
  type VegaModelsResult,
  type VegaSettings,
  type VegaSettingsPatch,
  type VegaState,
  type VegaTestResult,
} from "@/bridge/types";
import type { MockVegaHost } from "@/bridge/mockVega";
import { failureText } from "./failureText";

export * from "./vegaModel";

/* ————————————————————————————————————————————————————————————————————————————
   Vega settings bridge. In the Mac app `window.nova` is there and the app's
   VegaDesk answers. In a browser preview and in the demo, a small mock host
   answers with believable data so the page still works.
   ———————————————————————————————————————————————————————————————————————————— */

let browserHost: MockVegaHost | null = null;

function hostBridge(): NovaBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

async function browser(): Promise<MockVegaHost> {
  if (!browserHost) {
    const { MockVegaHost: Host } = await import("@/bridge/mockVega");
    browserHost = new Host();
  }
  return browserHost;
}

async function call<T>(method: string, payload?: unknown): Promise<T> {
  const bridge = hostBridge();
  if (bridge) return bridge.invoke<T>(method, payload);
  return (await browser()).invoke<T>(method, payload);
}

/** Told about every Vega state that comes back, so the bar's helper state stays current. */
const watchers = new Set<(state: VegaState) => void>();

export function onVegaState(watcher: (state: VegaState) => void): () => void {
  watchers.add(watcher);
  return () => watchers.delete(watcher);
}

function tell(state: VegaState): VegaState {
  watchers.forEach((watcher) => {
    try {
      watcher(state);
    } catch {
      // A listener must never break a settings call.
    }
  });
  return state;
}

export async function vegaGet(): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaGet));
}

/** Gives a sentence to Vega's floating bar: do it on the PC, or only answer it. */
export async function vegaAsk(text: string, as: VegaAsk): Promise<VegaState>;
export async function vegaAsk(input: { text: string; as: VegaAsk }): Promise<VegaState>;
export async function vegaAsk(textOrInput: string | { text: string; as: VegaAsk }, as?: VegaAsk): Promise<VegaState> {
  const text = typeof textOrInput === "string" ? textOrInput : textOrInput.text;
  const kind = typeof textOrInput === "string" ? as : textOrInput.as;
  return tell(await call<VegaState>(BridgeMethods.vegaAsk, { text, as: kind }));
}

export async function vegaSet(settings: VegaSettingsPatch): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaSet, { settings }));
}

export async function vegaAddService(input: VegaAddServiceInput): Promise<VegaAddServiceResult> {
  return tell(
    await call<VegaAddServiceResult>(BridgeMethods.vegaAddService, {
      name: input.name,
      format: input.format,
      address: input.address,
      key: input.key,
    }),
  ) as VegaAddServiceResult;
}

export async function vegaRemoveService(service: string): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaRemoveService, { service }));
}

export async function vegaSetKey(service: string, key: string): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaSetKey, { service, key }));
}

export async function vegaRemoveKey(service: string): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaRemoveKey, { service }));
}

export async function vegaTest(job: VegaJob | "search"): Promise<VegaTestResult> {
  return call<VegaTestResult>(BridgeMethods.vegaTest, { job });
}

export async function vegaModels(service: string): Promise<VegaModel[]> {
  const reply = await call<VegaModelsResult>(BridgeMethods.vegaModels, { service });
  return Array.isArray(reply?.models) ? reply.models : [];
}

export async function vegaShow(): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaShow));
}

export async function vegaForget(): Promise<VegaState> {
  return tell(await call<VegaState>(BridgeMethods.vegaForget));
}

/** The models fetched for one service, kept by service id. */
export interface ServiceModels {
  status: "loading" | "ready" | "error";
  models: VegaModel[];
  error: string | null;
}

export interface VegaApi {
  state: VegaState | null;
  loading: boolean;
  error: string | null;
  reload: () => Promise<void>;
  /** Saves only the top-level parts built by `build`, from the newest settings. */
  publish: (build: (settings: VegaSettings) => VegaSettingsPatch) => Promise<VegaState>;
  addService: (
    input: VegaAddServiceInput,
    onSaved?: () => void,
  ) => Promise<{
    state: VegaState;
    added: string;
    models: ServiceModels;
  }>;
  removeService: (service: string) => Promise<VegaState>;
  setKey: (service: string, key: string, onSaved?: () => void) => Promise<VegaState>;
  removeKey: (service: string) => Promise<VegaState>;
  test: (job: VegaJob | "search") => Promise<VegaTestResult>;
  modelsByService: Record<string, ServiceModels>;
  refreshModels: (service: string) => Promise<ServiceModels>;
  show: () => Promise<void>;
  forget: () => Promise<void>;
}

interface PendingPatch {
  seq: number;
  patch: VegaSettingsPatch;
}

function applyPatch(state: VegaState, patch: VegaSettingsPatch): VegaState {
  return {
    ...state,
    settings: { ...state.settings, ...patch, services: state.settings.services },
  };
}

function onlyChangedParts(patch: VegaSettingsPatch): VegaSettingsPatch {
  const out: VegaSettingsPatch = {};
  const source = patch as Record<string, unknown>;
  const keys: Array<keyof VegaSettingsPatch> = [
    "enabled",
    "brain",
    "hearing",
    "speaking",
    "live",
    "search",
    "everyStep",
    "remembers",
    "watchesLive",
    "agent",
    "confirm",
  ];
  for (const key of keys) {
    if (Object.prototype.hasOwnProperty.call(source, key) && source[key] !== undefined) {
      (out as Record<string, unknown>)[key] = source[key];
    }
  }
  return out;
}

/** Loads Vega's settings and keys, and wraps every call the page makes. */
export function useVega(): VegaApi {
  const [state, setStateValue] = useState<VegaState | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [modelsByService, setModelsByServiceState] = useState<Record<string, ServiceModels>>({});

  const alive = useRef(true);
  const confirmedRef = useRef<VegaState | null>(null);
  const stateRef = useRef<VegaState | null>(null);
  const pendingRef = useRef<PendingPatch[]>([]);
  const seqRef = useRef(0);
  const adoptedSeqRef = useRef(0);
  const modelsRef = useRef<Record<string, ServiceModels>>({});
  const modelRequestRef = useRef<Record<string, number>>({});
  const attemptedRef = useRef(new Set<string>());
  const activeStateCalls = useRef(0);
  const stateCallsOverlapped = useRef(false);

  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);

  const setModels = useCallback(
    (update: (previous: Record<string, ServiceModels>) => Record<string, ServiceModels>) => {
      const next = update(modelsRef.current);
      modelsRef.current = next;
      if (alive.current) setModelsByServiceState(next);
    },
    [],
  );

  const recompute = useCallback(() => {
    const base = confirmedRef.current;
    if (!base) return;
    let next = base;
    for (const pending of pendingRef.current) next = applyPatch(next, pending.patch);
    stateRef.current = next;
    if (alive.current) setStateValue(next);
  }, []);

  /** Adopts an answer only when it is not older than the last one taken. */
  const adopt = useCallback(
    (seq: number, answer: VegaState) => {
      if (seq <= adoptedSeqRef.current) return false;
      adoptedSeqRef.current = seq;
      confirmedRef.current = answer;
      pendingRef.current = pendingRef.current.filter((item) => item.seq > seq);
      recompute();
      return true;
    },
    [recompute],
  );

  /** A state-changing call answered while another one ran may carry a state from
   *  before the other's change; once the last one ends, read the state again. */
  const beginStateCall = useCallback(() => {
    activeStateCalls.current += 1;
    if (activeStateCalls.current > 1) stateCallsOverlapped.current = true;
  }, []);

  const endStateCall = useCallback(() => {
    activeStateCalls.current -= 1;
    if (activeStateCalls.current > 0 || !stateCallsOverlapped.current) return;
    stateCallsOverlapped.current = false;
    const seq = ++seqRef.current;
    void vegaGet().then(
      (next) => {
        if (alive.current) adopt(seq, next);
      },
      () => {
        /* the answers already taken stay */
      },
    );
  }, [adopt]);

  const reload = useCallback(async () => {
    setLoading(true);
    try {
      const seq = ++seqRef.current;
      const next = await vegaGet();
      if (!alive.current) return;
      adoptedSeqRef.current = seq;
      confirmedRef.current = next;
      pendingRef.current = [];
      stateRef.current = next;
      setStateValue(next);
      setError(null);
    } catch (reason) {
      if (alive.current) setError(failureText(reason, "Vega settings could not be loaded. Try again."));
    } finally {
      if (alive.current) setLoading(false);
    }
  }, []);

  useEffect(() => {
    void reload();
  }, [reload]);

  const loadModels = useCallback(
    async (service: string): Promise<ServiceModels> => {
      const request = (modelRequestRef.current[service] ?? 0) + 1;
      modelRequestRef.current[service] = request;
      setModels((previous) => ({
        ...previous,
        [service]: {
          status: "loading",
          models: previous[service]?.status === "ready" ? previous[service].models : [],
          error: null,
        },
      }));
      let result: ServiceModels;
      try {
        const list = await vegaModels(service);
        result = { status: "ready", models: list, error: null };
      } catch (reason) {
        result = {
          status: "error",
          models: [],
          error: failureText(reason, "The models could not be fetched. Try again."),
        };
      }
      if (alive.current && modelRequestRef.current[service] === request) {
        setModels((previous) => ({ ...previous, [service]: result }));
      }
      return result;
    },
    [setModels],
  );

  const publish = useCallback(
    async (build: (settings: VegaSettings) => VegaSettingsPatch): Promise<VegaState> => {
      const current = stateRef.current;
      if (!current) throw new Error("Vega settings are not ready yet.");
      const patch = onlyChangedParts(build(current.settings));
      if (Object.keys(patch).length === 0) return current;
      const seq = ++seqRef.current;
      pendingRef.current = [...pendingRef.current, { seq, patch }];
      recompute();
      beginStateCall();
      try {
        const answer = await vegaSet(patch);
        const adopted = adopt(seq, answer);
        // A host can accept the patch but ignore a switch it doesn't know.
        if (adopted && patch.watchesLive !== undefined && (answer.settings.watchesLive !== false) !== patch.watchesLive) {
          throw new Error(patch.watchesLive
            ? "Live screen watching is still off."
            : "Vega can still watch the screen during a talk.");
        }
        return answer;
      } catch (reason) {
        pendingRef.current = pendingRef.current.filter((item) => item.seq !== seq);
        recompute();
        throw reason;
      } finally {
        endStateCall();
      }
    },
    [adopt, beginStateCall, endStateCall, recompute],
  );

  const addService = useCallback(
    async (input: VegaAddServiceInput, onSaved?: () => void) => {
      const seq = ++seqRef.current;
      beginStateCall();
      let reply: VegaAddServiceResult;
      try {
        reply = await vegaAddService(input);
        const { added: _added, ...answer } = reply;
        adopt(seq, answer);
        onSaved?.();
      } finally {
        endStateCall();
      }
      const { added, ...answer } = reply;
      attemptedRef.current.add(added);
      const loaded = await loadModels(added);
      return { state: stateRef.current ?? answer, added, models: loaded };
    },
    [adopt, beginStateCall, endStateCall, loadModels],
  );

  const removeService = useCallback(
    async (service: string): Promise<VegaState> => {
      const seq = ++seqRef.current;
      beginStateCall();
      try {
        const reply = await vegaRemoveService(service);
        modelRequestRef.current[service] = (modelRequestRef.current[service] ?? 0) + 1;
        attemptedRef.current.delete(service);
        setModels((previous) => {
          if (!(service in previous)) return previous;
          const next = { ...previous };
          delete next[service];
          return next;
        });
        adopt(seq, reply);
        return reply;
      } finally {
        endStateCall();
      }
    },
    [adopt, beginStateCall, endStateCall, setModels],
  );

  const setKey = useCallback(
    async (service: string, key: string, onSaved?: () => void): Promise<VegaState> => {
      const seq = ++seqRef.current;
      beginStateCall();
      try {
        const reply = await vegaSetKey(service, key);
        adopt(seq, reply);
        onSaved?.();
        if (service !== "search") {
          attemptedRef.current.add(service);
          void loadModels(service);
        }
        return reply;
      } finally {
        endStateCall();
      }
    },
    [adopt, beginStateCall, endStateCall, loadModels],
  );

  const removeKey = useCallback(
    async (service: string): Promise<VegaState> => {
      const seq = ++seqRef.current;
      beginStateCall();
      try {
        const reply = await vegaRemoveKey(service);
        adopt(seq, reply);
        if (service !== "search") {
          modelRequestRef.current[service] = (modelRequestRef.current[service] ?? 0) + 1;
          setModels((previous) => {
            if (!(service in previous)) return previous;
            const next = { ...previous };
            delete next[service];
            return next;
          });
          const found = reply.settings.services.find((item) => item.id === service);
          if (found && reply.needsKey[service]) attemptedRef.current.delete(service);
        }
        return reply;
      } finally {
        endStateCall();
      }
    },
    [adopt, beginStateCall, endStateCall, setModels],
  );

  const refreshModels = useCallback(
    async (service: string): Promise<ServiceModels> => {
      attemptedRef.current.add(service);
      return loadModels(service);
    },
    [loadModels],
  );

  const test = useCallback((job: VegaJob | "search") => vegaTest(job), []);

  const show = useCallback(async () => {
    const seq = ++seqRef.current;
    beginStateCall();
    try {
      adopt(seq, await vegaShow());
    } finally {
      endStateCall();
    }
  }, [adopt, beginStateCall, endStateCall]);

  const forget = useCallback(async () => {
    const seq = ++seqRef.current;
    beginStateCall();
    try {
      adopt(seq, await vegaForget());
    } finally {
      endStateCall();
    }
  }, [adopt, beginStateCall, endStateCall]);

  // One fetch per service when the page opens, and only when its key is there.
  useEffect(() => {
    if (!state) return;
    for (const service of state.settings.services) {
      if (attemptedRef.current.has(service.id)) continue;
      if (state.keys[service.id] || !state.needsKey[service.id]) {
        attemptedRef.current.add(service.id);
        void loadModels(service.id);
      }
    }
  }, [state, loadModels]);

  return {
    state,
    loading,
    error,
    reload,
    publish,
    addService,
    removeService,
    setKey,
    removeKey,
    test,
    modelsByService,
    refreshModels,
    show,
    forget,
  };
}
