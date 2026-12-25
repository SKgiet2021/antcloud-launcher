import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  nova: {
    state: {
      settings: { confirmStop: false },
      snapshot: { keepAliveEnabled: false, vmIp: "10.0.0.1" as string | null },
      plan: { vmId: 101 as number | null },
      vmIp: "10.0.0.1" as string | null,
      machine: { ip: "10.0.0.1" },
    },
    stop: vi.fn<() => Promise<void>>(),
    disconnect: vi.fn<() => Promise<void>>(),
  },
  toast: {
    ok: vi.fn(),
    error: vi.fn(),
    info: vi.fn(),
    warn: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", () => ({ nova: mocks.nova, toast: mocks.toast }));

import { requestDisconnect, requestStop } from "@/lib/nova/sessionActions";

type DialogPrototype = {
  showModal?: () => void;
  close?: () => void;
};

const dialogPrototype = (window.HTMLDialogElement ?? window.HTMLElement).prototype as DialogPrototype;
const originalDescriptors = {
  showModal: Object.getOwnPropertyDescriptor(dialogPrototype, "showModal"),
  close: Object.getOwnPropertyDescriptor(dialogPrototype, "close"),
};

let showModal: ReturnType<typeof vi.fn>;
let close: ReturnType<typeof vi.fn>;

function stubDialog() {
  showModal = vi.fn(function (this: HTMLElement) {
    this.setAttribute("open", "");
  });
  close = vi.fn(function (this: HTMLElement) {
    this.removeAttribute("open");
  });
  Object.defineProperty(dialogPrototype, "showModal", { configurable: true, writable: true, value: showModal });
  Object.defineProperty(dialogPrototype, "close", { configurable: true, writable: true, value: close });
}

function restoreDialogStub() {
  for (const key of ["showModal", "close"] as const) {
    const descriptor = originalDescriptors[key];
    if (descriptor) {
      Object.defineProperty(dialogPrototype, key, descriptor);
    } else {
      delete dialogPrototype[key];
    }
  }
}

function dialogParts() {
  const dialog = document.querySelector("dialog");
  if (!dialog) throw new Error("confirmation dialog was not opened");
  const cancel = dialog.querySelector<HTMLButtonElement>('[data-action="cancel"]');
  const confirm = dialog.querySelector<HTMLButtonElement>('[data-action="confirm"]');
  if (!cancel || !confirm) throw new Error("confirmation dialog buttons are missing");
  return { dialog, cancel, confirm };
}

async function flushAsync() {
  for (let i = 0; i < 6; i += 1) await Promise.resolve();
}

function deferred() {  let resolve!: () => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<void>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

beforeEach(() => {
  mocks.nova.state.settings.confirmStop = false;
  mocks.nova.state.snapshot.keepAliveEnabled = false;
  mocks.nova.state.snapshot.vmIp = "10.0.0.1";
  mocks.nova.state.plan.vmId = 101;
  mocks.nova.state.vmIp = "10.0.0.1";
  mocks.nova.state.machine.ip = "10.0.0.1";
  mocks.nova.stop.mockReset().mockResolvedValue(undefined);
  mocks.nova.disconnect.mockReset().mockResolvedValue(undefined);
  mocks.toast.ok.mockReset();
  mocks.toast.error.mockReset();
  mocks.toast.info.mockReset();
  mocks.toast.warn.mockReset();
  document.body.innerHTML = "";
  stubDialog();
});

afterEach(() => {
  document.body.innerHTML = "";
  restoreDialogStub();
  vi.restoreAllMocks();
});

describe("session stop actions", () => {
  it("notifies only after the host finishes stopping", async () => {
    const pending = deferred();
    mocks.nova.stop.mockReturnValueOnce(pending.promise);

    const stopping = requestStop();
    expect(showModal).not.toHaveBeenCalled();
    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
    expect(mocks.toast.ok).not.toHaveBeenCalled();
    expect(mocks.toast.info).not.toHaveBeenCalled();

    pending.resolve();
    await stopping;
    expect(mocks.toast.ok).toHaveBeenCalledTimes(1);
    expect(mocks.toast.ok).toHaveBeenCalledWith(
      "Your PC is shutting down",
      expect.stringContaining("start it again"),
    );
  });

  it("approves Stop PC explicitly and restores focus after closing", async () => {
    mocks.nova.state.settings.confirmStop = true;
    const opener = document.createElement("button");
    document.body.append(opener);
    opener.focus();

    const pending = deferred();
    mocks.nova.stop.mockReturnValueOnce(pending.promise);

    const stopping = requestStop();
    const { dialog, cancel, confirm } = dialogParts();
    expect(showModal).toHaveBeenCalledTimes(1);
    expect(document.activeElement).toBe(cancel);
    expect(confirm.textContent).toContain("Stop PC");
    expect(dialog.textContent).toMatch(/stop your PC now/i);
    expect(dialog.textContent).toMatch(/it shuts down/i);

    confirm.focus();
    const enter = new KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
    expect(confirm.dispatchEvent(enter)).toBe(false);
    expect(mocks.nova.stop).not.toHaveBeenCalled();

    cancel.focus();
    dialog.dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", bubbles: true, cancelable: true }));
    expect(document.activeElement).toBe(confirm);
    dialog.dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", bubbles: true, cancelable: true }));
    expect(document.activeElement).toBe(cancel);

    confirm.click();
    await flushAsync();
    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
    expect(close).toHaveBeenCalledTimes(1);
    expect(document.querySelector("dialog")).toBeNull();
    expect(document.activeElement).toBe(opener);
    expect(mocks.toast.ok).not.toHaveBeenCalled();

    pending.resolve();
    await stopping;
    expect(mocks.toast.ok).toHaveBeenCalledTimes(1);
  });

  it("cancels by default without calling the host", async () => {
    mocks.nova.state.settings.confirmStop = true;
    const opener = document.createElement("button");
    document.body.append(opener);
    opener.focus();
    const legacyConfirm = vi.spyOn(window, "confirm");

    const stopping = requestStop();
    const { cancel } = dialogParts();
    expect(document.activeElement).toBe(cancel);
    cancel.click();
    await stopping;

    expect(legacyConfirm).not.toHaveBeenCalled();
    expect(close).toHaveBeenCalledTimes(1);
    expect(document.querySelector("dialog")).toBeNull();
    expect(document.activeElement).toBe(opener);
    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(mocks.toast.ok).not.toHaveBeenCalled();
    expect(mocks.toast.error).not.toHaveBeenCalled();
  });

  it("treats Escape and native cancel as safe cancellation", async () => {
    mocks.nova.state.settings.confirmStop = true;

    const first = requestStop();
    dialogParts().dialog.dispatchEvent(
      new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }),
    );
    await first;

    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(document.querySelector("dialog")).toBeNull();

    const second = requestStop();
    dialogParts().dialog.dispatchEvent(new Event("cancel", { cancelable: true }));
    await second;

    expect(showModal).toHaveBeenCalledTimes(2);
    expect(close).toHaveBeenCalledTimes(2);
    expect(mocks.nova.stop).not.toHaveBeenCalled();
  });

  it("does not stop a stale machine after approval was pending", async () => {
    mocks.nova.state.settings.confirmStop = true;
    const stopping = requestStop();
    const { confirm } = dialogParts();

    mocks.nova.state.plan.vmId = 202;
    confirm.click();
    await stopping;

    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(mocks.toast.ok).not.toHaveBeenCalled();
    expect(close).toHaveBeenCalledTimes(1);
  });

  it("fails closed when showModal throws or is unavailable", async () => {
    mocks.nova.state.settings.confirmStop = true;
    showModal.mockImplementationOnce(() => {
      throw new Error("not supported");
    });

    await requestStop();
    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(document.querySelector("dialog")).toBeNull();

    Object.defineProperty(dialogPrototype, "showModal", { configurable: true, writable: true, value: undefined });
    await requestStop();
    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(document.querySelector("dialog")).toBeNull();
    expect(mocks.toast.error).not.toHaveBeenCalled();
  });

  it("confirms once and sends one host stop for concurrent calls", async () => {
    mocks.nova.state.settings.confirmStop = true;
    const pending = deferred();
    mocks.nova.stop.mockReturnValueOnce(pending.promise);

    const first = requestStop();
    const second = requestStop();

    expect(second).toBe(first);
    expect(showModal).toHaveBeenCalledTimes(1);
    const { confirm } = dialogParts();
    confirm.click();
    await flushAsync();

    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
    pending.resolve();
    await Promise.all([first, second]);
    expect(mocks.toast.ok).toHaveBeenCalledTimes(1);
  });

  it("confirms a regular disconnect that will stop the machine", async () => {
    mocks.nova.state.settings.confirmStop = true;
    mocks.nova.state.snapshot.keepAliveEnabled = false;

    const cancelled = requestDisconnect();
    const { dialog, cancel } = dialogParts();
    expect(dialog.textContent).toMatch(/shuts down/i);
    expect(dialog.textContent).toContain("Stop PC");
    cancel.click();
    await cancelled;
    expect(mocks.nova.disconnect).not.toHaveBeenCalled();

    const approved = requestDisconnect();
    dialogParts().confirm.click();
    await approved;
    expect(mocks.nova.disconnect).toHaveBeenCalledTimes(1);
    expect(mocks.toast.info).toHaveBeenCalledWith("Stream closed", expect.stringContaining("shutting down"));
  });

  it("labels a warm disconnect and never asks to stop", async () => {
    mocks.nova.state.settings.confirmStop = true;
    mocks.nova.state.snapshot.keepAliveEnabled = true;
    const pending = deferred();
    mocks.nova.disconnect.mockReturnValueOnce(pending.promise);

    const disconnecting = requestDisconnect();
    expect(showModal).not.toHaveBeenCalled();
    expect(document.querySelector("dialog")).toBeNull();
    expect(mocks.toast.info).not.toHaveBeenCalled();

    pending.resolve();
    await disconnecting;
    expect(mocks.toast.info).toHaveBeenCalledWith(
      expect.stringContaining("PC kept on"),
      expect.stringContaining("Stop it from Home"),
    );
  });

  it("handles host errors without a success toast and allows a retry", async () => {
    mocks.nova.stop.mockRejectedValueOnce(new Error("host unavailable"));

    await expect(requestStop()).resolves.toBeUndefined();

    expect(mocks.toast.error).toHaveBeenCalledWith("Could not stop your PC", "host unavailable");
    expect(mocks.toast.ok).not.toHaveBeenCalled();

    await requestStop();
    expect(mocks.nova.stop).toHaveBeenCalledTimes(2);
    expect(mocks.toast.ok).toHaveBeenCalledTimes(1);
  });
});
