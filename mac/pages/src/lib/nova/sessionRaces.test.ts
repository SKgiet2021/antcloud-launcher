import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { FakeBridge } from "../../../tests/fakeBridge";
import { requestDisconnect, requestStop } from "./sessionActions";
import { useDownloads } from "./useDownloads";
import { useFiles } from "./useFiles";

const mocks = vi.hoisted(() => ({
  nova: { state: {}, stop: vi.fn(), disconnect: vi.fn() },
  toast: { info: vi.fn(), ok: vi.fn(), error: vi.fn() },
}));
vi.mock("./useNova", () => mocks);
vi.mock("./stopDialog", () => ({ confirmActionDialog: async () => true }));

class DelayedBridge extends FakeBridge {
  private replies = new Map<string, Promise<unknown>>();

  delay(method: string) {
    let release!: (value: unknown) => void;
    this.replies.set(method, new Promise((resolve) => { release = resolve; }));
    return release;
  }

  override async invoke<T>(method: string, payload?: unknown): Promise<T> {
    const delayed = this.replies.get(method);
    if (!delayed) return super.invoke<T>(method, payload);
    this.replies.delete(method);
    return delayed as Promise<T>;
  }
}

const plan = { planName: "Old plan", totalMinutes: 100, leftMinutes: 80, usedMinutes: 20 };
const live = { state: "Streaming", onSince: "2026-12-20T12:00:00Z", vmIp: "192.0.2.5" };
let controller: HostSessionController | undefined;

async function restored(bridge: DelayedBridge) {
  bridge.responses.set(BridgeMethods.sessionCurrent, { snapshot: live, plan });
  controller = new HostSessionController(bridge);
  await new Promise<void>((resolve) => setTimeout(resolve, 0));
  return controller;
}

afterEach(() => {
  controller?.dispose();
  vi.clearAllMocks();
  vi.unstubAllGlobals();
});

it.each(["stop", "disconnect"])("ignores an old %s approval when the same PC restarts", async (action) => {
  const bridge = new DelayedBridge();
  const host = await restored(bridge);
  mocks.nova.state = { ...host.state, settings: { confirmStop: true } };
  const answer = action === "stop" ? requestStop() : requestDisconnect();
  bridge.emit(BridgeEvents.snapshotChanged, { ...live, onSince: "2026-12-20T13:00:00Z" });
  mocks.nova.state = host.state;
  await answer;
  expect(mocks.toast.info).toHaveBeenCalledWith("Your PC changed", expect.any(String));
  expect(mocks.nova.stop).not.toHaveBeenCalled();
  expect(mocks.nova.disconnect).not.toHaveBeenCalled();
});

it("does not restore an account when an old login finishes after logout", async () => {
  const bridge = new DelayedBridge();
  const host = await restored(bridge);
  const release = bridge.delay(BridgeMethods.sessionImportSaved);
  const login = host.importSaved();
  await host.logout();
  release(plan);
  await login;
  expect(host.state.plan).toBeNull();
});

it("does not restore someone's history when a read finishes after logout", async () => {
  const bridge = new DelayedBridge();
  const host = await restored(bridge);
  bridge.responses.set(BridgeMethods.sessionLoginWithRefresh, plan);
  const release = bridge.delay(BridgeMethods.historyList);
  const login = host.loginWithRefresh();
  await Promise.resolve();
  await Promise.resolve();
  await host.logout();
  release([{ id: "old", minutes: 12 }]);
  await login;
  expect(host.state.recent).toEqual([]);
});

it("keeps the latest warning and cancellation when older reads or actions return", async () => {
  const bridge = new DelayedBridge();
  vi.stubGlobal("nova", bridge);
  const list = bridge.delay(BridgeMethods.filesList);
  const get = bridge.delay(BridgeMethods.downloadsGet);
  const root = createRoot(document.createElement("div"));
  let files!: ReturnType<typeof useFiles>;
  let downloads!: ReturnType<typeof useDownloads>;
  function Probe() {
    files = useFiles();
    downloads = useDownloads();
    return null;
  }
  const cancelled = { items: [{ id: "1", state: "cancelled" }] };
  const warning = { armed: true, phase: "ask" };
  const push = () => {
    bridge.emit(BridgeEvents.filesChanged, cancelled);
    bridge.emit(BridgeEvents.downloadsChanged, warning);
  };
  try {
    await act(async () => root.render(createElement(Probe)));
    await act(async () => {
      push();
      list({ items: [] });
      get({ armed: false, phase: "off" });
    });
    expect.soft(files.status).toEqual(cancelled);
    expect.soft(downloads.status).toEqual(warning);
    await act(async () => {
      const send = bridge.delay(BridgeMethods.filesSend);
      const cancel = bridge.delay(BridgeMethods.downloadsCancel);
      const pending = [files.send(["/tmp/file"]), downloads.cancel()];
      push();
      send({ items: [{ id: "1", state: "sending" }] });
      cancel({ armed: false, phase: "off" });
      await Promise.all(pending);
    });
    expect.soft(files.status).toEqual(cancelled);
    expect.soft(downloads.status).toEqual(warning);
    expect(mocks.toast.ok).not.toHaveBeenCalled();
  } finally {
    act(() => root.unmount());
  }
});
