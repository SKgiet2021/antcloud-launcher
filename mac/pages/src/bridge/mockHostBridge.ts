import { MockSessionController, type NovaEvent, type NovaState } from "@/lib/nova/mockController";
import { MockVegaHost } from "./mockVega";
import type { StreamPreset, StreamSettings, StreamStatus, PlanSnapshot, ScheduleConfig, SessionState } from "@/lib/nova/types";
import {
  BridgeEvents,
  BridgeMethods,
  type EnvironmentSnapshot,
  type FromPcStatus,
  type GpuStatus,
  type HostSnapshotWire,
  type LogLineWire,
  type NovaBridge,
  type SessionRecordWire,
  type SessionEventPayload,
  type UpdateCheckResult,
} from "./types";

/* ————————————————————————————————————————————————————————————————————————————
   MockHostBridge — the host transport contract implemented over the demo
   MockSessionController. It lets the UI, tests and `?bridge=mock` exercise
   the FULL bridge path (HostSessionController ⇄ NovaBridge) without Windows.

   • invoke(method, payload) maps 1:1 onto the bridge method table.
   • on(event, cb) delivers the bridge event set, derived by diffing the
     mock's state — exactly what a real host pushes.
   • It must never be used in production when a real `window.nova` exists;
     bridge.ts guards that.
   ———————————————————————————————————————————————————————————————————————————— */

interface MockSecondDisplay {
  running: boolean;
  state: "idle" | "notReady" | "needsPairing" | "pairing" | "starting" | "running" | "stopping";
  pin: string | null;
  reason: null;
  error: string | null;
  pid: number | null;
  address: string | null;
}

interface ParsedEvent {
  type: NovaEvent["type"];
  minutes?: number;
}

export class MockHostBridge implements NovaBridge {
  private handlers = new Map<string, Set<(payload: unknown) => void>>();
  private prev: NovaState | null = null;
  private unsubMock: () => void;
  private unsubEvents: () => void;
  private vega = new MockVegaHost();
  private secondDisplay: MockSecondDisplay = {
    running: false,
    state: "idle",
    pin: null,
    reason: null,
    error: null,
    pid: null,
    address: null,
  };
  /** One file already in Downloads > From PC, so the demo tray has a story. */
  private fromPc: FromPcStatus = {
    helper: "ok",
    folder: "To Mac",
    skipped: 0,
    items: [
      {
        id: "pc-1",
        name: "packing list.pdf",
        totalBytes: 18432,
        receivedBytes: 18432,
        state: "done",
        savedName: "packing list.pdf",
        error: null,
      },
    ],
  };

  constructor(private readonly mock: MockSessionController) {
    this.prev = mock.state;
    this.unsubMock = mock.subscribe(() => this.diffAndEmit());
    this.unsubEvents = mock.on((e) => this.forwardEvent(e));
  }

  /** Stop diffing; the bridge is done. */
  dispose(): void {
    this.unsubMock();
    this.unsubEvents();
    this.handlers.clear();
  }

  async invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    const m = this.mock;
    switch (method) {
      case BridgeMethods.sessionLoginWithRefresh:
        return m.loginWithRefresh() as Promise<T>;
      case BridgeMethods.sessionLogin:
        return m.login(
          (payload as { email: string }).email,
          (payload as { password: string }).password,
        ) as Promise<T>;
      case BridgeMethods.sessionSendOtp:
        return m.sendOtp((payload as { phone: string }).phone) as Promise<T>;
      case BridgeMethods.sessionLoginWithOtp:
        return m.loginWithOtp(
          (payload as { phone: string }).phone,
          (payload as { otp: string }).otp,
        ) as Promise<T>;
      case BridgeMethods.sessionLogout:
        return m.logout() as Promise<T>;
      case BridgeMethods.sessionStart:
        return m.start(payload as { settings: StreamSettings; keepAlive: boolean }) as Promise<T>;
      case BridgeMethods.sessionConnect:
        return m.connect((payload as { settings: StreamSettings }).settings) as Promise<T>;
      case BridgeMethods.sessionEnableKeepAlive:
        return m.enableKeepAlive((payload as { settings: StreamSettings }).settings) as Promise<T>;
      case BridgeMethods.sessionResolveLeave:
        return m.resolveLeave((payload as { keep?: boolean } | undefined)?.keep === true) as Promise<T>;
      case BridgeMethods.sessionDisconnect:
        return m.disconnect() as Promise<T>;
      case BridgeMethods.sessionStop:
        return m.stop() as Promise<T>;
      case BridgeMethods.sessionDismissError:
        return Promise.resolve(m.clearError()) as Promise<T>;
      case BridgeMethods.sessionImportSaved:
        // The mock always has a "stored" refresh token — real host may not.
        return m.loginWithRefresh() as Promise<T>;
      case BridgeMethods.settingsGet:
        return Promise.resolve(m.state.settings) as Promise<T>;
      case BridgeMethods.settingsSet:
        return m.setSettings((payload ?? {}) as Partial<StreamSettings>) as Promise<T>;
      case BridgeMethods.settingsApplyPreset:
        m.applyPreset((payload as { preset: StreamPreset }).preset);
        return Promise.resolve({ ok: true }) as Promise<T>;
      case BridgeMethods.scheduleGet:
        return Promise.resolve(m.state.schedule) as Promise<T>;
      case BridgeMethods.scheduleSet:
        return m.setSchedule(payload as ScheduleConfig) as Promise<T>;
      case BridgeMethods.scheduleSkip: {
        const skip = payload as { readyAt: string; undo?: boolean };
        return m.skipNextStart(skip.readyAt, skip.undo === true) as Promise<T>;
      }
      case BridgeMethods.keepAliveToggle:
        m.toggleKeepAlive();
        return Promise.resolve({ ok: true }) as Promise<T>;
      case BridgeMethods.keepAliveSet:
        m.setKeepAlive(Boolean((payload as { enabled?: boolean } | undefined)?.enabled));
        return Promise.resolve({ ok: true }) as Promise<T>;
      case BridgeMethods.recordingScreenshot: {
        const format = (payload as { format?: "PNG" | "JPEG" } | undefined)?.format;
        return m.takeScreenshot(format).then((path) => ({ ok: true, path })) as Promise<T>;
      }
      case BridgeMethods.environmentGet:
      case BridgeMethods.environmentRecheck:
        return Promise.resolve(this.environment()) as Promise<T>;
      case BridgeMethods.diagnosticsGet:
        return Promise.resolve({
          generatedAt: new Date().toISOString(),
          lines: [],
        }) as Promise<T>;
      case BridgeMethods.historyList:
        return Promise.resolve(this.historyWire()) as Promise<T>;
      case BridgeMethods.logsTail:
        return Promise.resolve([] as LogLineWire[]) as Promise<T>;
      case BridgeMethods.clipboardPaste:
        return Promise.resolve({
          ok: true,
          message: "Staged — press Ctrl+Alt+Shift+V inside the VM.",
        }) as Promise<T>;
      case BridgeMethods.fromPcList:
        return Promise.resolve(structuredClone(this.fromPc)) as Promise<T>;
      case BridgeMethods.fromPcCancel: {
        const id = (payload as { id?: string } | undefined)?.id;
        const item = this.fromPc.items.find((i) => i.id === id);
        if (item && (item.state === "queued" || item.state === "receiving")) {
          item.state = "cancelled";
          item.error = null;
          this.emit(BridgeEvents.fromPcChanged, structuredClone(this.fromPc));
        }
        return Promise.resolve(structuredClone(this.fromPc)) as Promise<T>;
      }
      case BridgeMethods.fromPcRetry: {
        const id = (payload as { id?: string } | undefined)?.id;
        const item = this.fromPc.items.find((i) => i.id === id);
        if (item) {
          item.state = "queued";
          item.receivedBytes = 0;
          item.savedName = null;
          item.error = null;
          this.emit(BridgeEvents.fromPcChanged, structuredClone(this.fromPc));
        }
        return Promise.resolve(structuredClone(this.fromPc)) as Promise<T>;
      }
      case BridgeMethods.fromPcShow:
        return Promise.resolve({ ok: true }) as Promise<T>;
      case BridgeMethods.gpuStatus:
        return Promise.resolve(this.gpuStatus()) as Promise<T>;
      case BridgeMethods.gpuOpen:
        return Promise.resolve({ ok: true }) as Promise<T>;
      case BridgeMethods.sessionMiniStream:
        await m.setMiniStream(Boolean((payload as { on?: boolean } | undefined)?.on));
        return null as T;
      case BridgeMethods.sessionSaveReplay:
        await m.saveReplay();
        return null as T;
      case BridgeMethods.shellOpenPlans:
      case BridgeMethods.shellOpenSupport:
      case BridgeMethods.windowMinimize:
      case BridgeMethods.windowMaximize:
      case BridgeMethods.windowClose:
        return Promise.resolve({ ok: true }) as Promise<T>;
      case BridgeMethods.updateCheck: {
        const available = m.state.flags.updateAvailable;
        if (available) m.runUpdate();
        const r: UpdateCheckResult = {
          available,
          latestVersion: available ? m.state.client.latestVersion : null,
          progress: available ? 0 : null,
        };
        return Promise.resolve(r) as Promise<T>;
      }
      case BridgeMethods.vegaGet:
      case BridgeMethods.vegaAsk:
      case BridgeMethods.vegaSet:
      case BridgeMethods.vegaAddService:
      case BridgeMethods.vegaRemoveService:
      case BridgeMethods.vegaSetKey:
      case BridgeMethods.vegaRemoveKey:
      case BridgeMethods.vegaTest:
      case BridgeMethods.vegaModels:
      case BridgeMethods.vegaShow:
      case BridgeMethods.vegaForget:
        return this.vega.invoke<T>(method, payload);
      case BridgeMethods.secondDisplayStatus:
        return Promise.resolve(structuredClone(this.secondDisplay)) as Promise<T>;
      case BridgeMethods.secondDisplayStart:
        if (this.secondDisplay.state === "idle" || this.secondDisplay.state === "notReady") {
          this.secondDisplay = {
            ...this.secondDisplay,
            running: true,
            state: "running",
            pin: null,
            reason: null,
            error: null,
            address: "127.0.0.1",
          };
          this.emit(BridgeEvents.secondDisplayChanged, structuredClone(this.secondDisplay));
        }
        return Promise.resolve(structuredClone(this.secondDisplay)) as Promise<T>;
      case BridgeMethods.secondDisplayStop:
        this.secondDisplay = {
          ...this.secondDisplay,
          running: false,
          state: "idle",
          pin: null,
          reason: null,
          error: null,
          pid: null,
          address: null,
        };
        this.emit(BridgeEvents.secondDisplayChanged, structuredClone(this.secondDisplay));
        return Promise.resolve(structuredClone(this.secondDisplay)) as Promise<T>;
      case BridgeMethods.secondDisplayPair:
        if (!this.secondDisplay.running && this.secondDisplay.state !== "pairing") {
          this.secondDisplay = {
            ...this.secondDisplay,
            state: "pairing",
            pin: "0427",
            reason: null,
            error: null,
          };
          this.emit(BridgeEvents.secondDisplayChanged, structuredClone(this.secondDisplay));
        }
        return Promise.resolve(structuredClone(this.secondDisplay)) as Promise<T>;
      default:
        return Promise.reject(new Error(`Unknown bridge method: ${method}`));
    }
  }

  on(event: string, handler: (payload: unknown) => void): () => void {
    let set = this.handlers.get(event);
    if (!set) {
      set = new Set();
      this.handlers.set(event, set);
    }
    set.add(handler);
    return () => set!.delete(handler);
  }

  /* ————————————————————————— internals ————————————————————————— */

  private emit(event: string, payload: unknown): void {
    this.handlers.get(event)?.forEach((h) => h(payload));
  }

  /** Sample data for the demo: off unless the demo settings share the card. */
  private gpuStatus(): GpuStatus {
    if (!this.mock.state.settings.gpuShare) {
      return { on: false, state: "off", busy: false, gpus: [], programs: [] };
    }
    return {
      on: true,
      state: "ready",
      busy: false,
      gpus: [{ name: "NVIDIA RTX A4000", memoryMB: 16384, usedMB: 512, busyPercent: 2 }],
      programs: [
        {
          id: "ollama",
          name: "Ollama",
          running: true,
          web: false,
          models: ["llama3.2:3b", "qwen2.5:7b"],
          address: "http://127.0.0.1:11434",
          error: null,
        },
        {
          id: "comfyui",
          name: "ComfyUI",
          running: true,
          web: true,
          models: [],
          address: "http://127.0.0.1:8188",
          error: null,
        },
      ],
    };
  }

  private environment(): EnvironmentSnapshot {    const s = this.mock.state;
    return {
      machine: {
        name: s.machine.name,
        region: s.machine.region,
        rttMs: s.machine.rttMs,
        ip: s.machine.ip,
        spec: s.machine.spec,
      },
      caps: { ...s.caps },
      client: {
        version: s.client.version,
        path: s.client.path,
        hash: s.client.hash,
      },
      latestVersion: s.client.latestVersion,
      updateProgress: s.client.updateProgress,
      updating: s.client.updating,
      maintenance: s.flags.maintenance,
    };
  }

  /** Every recorded session, newest first (the wire format the host keeps). */
  private historyWire(): SessionRecordWire[] {
    const seen = new Set<string>();
    const out: SessionRecordWire[] = [];
    for (const r of [...this.mock.state.recent, ...this.mock.state.archive]) {
      if (seen.has(r.id)) continue;
      seen.add(r.id);
      out.push({ ...r, start: r.start.toISOString() });
    }
    return out.sort((a, b) => (a.start < b.start ? 1 : -1));
  }

  /** Diff the mock's state into the discrete events a real host would push. */
  private diffAndEmit(): void {
    const cur = this.mock.state;
    const prev = this.prev;
    this.prev = cur;
    if (!prev) return;

    const snapWire: HostSnapshotWire = { ...cur.snapshot, updatedAt: cur.snapshot.updatedAt };
    if (JSON.stringify(stripUpdated(prev.snapshot)) !== JSON.stringify(stripUpdated(cur.snapshot)))
      this.emit(BridgeEvents.snapshotChanged, snapWire);

    if (JSON.stringify(prev.plan) !== JSON.stringify(cur.plan))
      this.emit(BridgeEvents.planChanged, cur.plan ? { ...cur.plan } : null);

    if (JSON.stringify(prev.stream) !== JSON.stringify(cur.stream))
      this.emit(BridgeEvents.streamStatusChanged, cur.stream ? { ...cur.stream } : null);

    if (JSON.stringify(prev.settings) !== JSON.stringify(cur.settings))
      this.emit(BridgeEvents.settingsChanged, { ...cur.settings });

    if (prev.settings.gpuShare !== cur.settings.gpuShare)
      this.emit(BridgeEvents.gpuChanged, this.gpuStatus());

    if (JSON.stringify(prev.schedule) !== JSON.stringify(cur.schedule))
      this.emit(BridgeEvents.scheduleChanged, { ...cur.schedule, days: [...cur.schedule.days] });

    const prevIds = new Set(prev.archive.map((r) => r.id));
    if (cur.archive.some((r) => !prevIds.has(r.id))) this.emit(BridgeEvents.historyChanged, this.historyWire());

    if (prev.client.latestVersion !== cur.client.latestVersion || prev.client.updateProgress !== cur.client.updateProgress || prev.client.updating !== cur.client.updating)
      this.emit(BridgeEvents.updateChanged, {
        latestVersion: cur.client.latestVersion,
        progress: cur.client.updateProgress,
        updating: cur.client.updating,
      });
  }

  /** Mock runtime events → the bridge's event vocabulary. */
  private forwardEvent(e: ParsedEvent): void {
    if (e.type === "warning") {
      this.emit(BridgeEvents.timeLeftWarning, { minutes: e.minutes });
      return;
    }
    const payload: SessionEventPayload = { type: e.type };
    this.emit(BridgeEvents.sessionEvent, payload);
  }
}

function stripUpdated(s: { updatedAt: string }): Record<string, unknown> {
  const { updatedAt: _updatedAt, ...rest } = s;
  return rest as Record<string, unknown>;
}
