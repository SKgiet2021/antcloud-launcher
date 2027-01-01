import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  nova: {
    state: {
      settings: { confirmStop: true },
      snapshot: { state: "Booting", keepAliveEnabled: false, vmIp: null as string | null } as { state: string; keepAliveEnabled: boolean; vmIp: string | null; queuePosition?: number | null },
      plan: { vmId: 101 as number | null },
      vmIp: null as string | null,
      machine: { ip: null as string | null },
    },
    stop: vi.fn<() => Promise<void>>(),
  },
  toast: { ok: vi.fn(), error: vi.fn(), info: vi.fn(), warn: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", () => ({ nova: mocks.nova, toast: mocks.toast }));

import { requestStop } from "@/lib/nova/sessionActions";

const dialogPrototype = (window.HTMLDialogElement ?? window.HTMLElement).prototype as {
  showModal?: () => void;
  close?: () => void;
};
const originalShowModal = Object.getOwnPropertyDescriptor(dialogPrototype, "showModal");
const originalClose = Object.getOwnPropertyDescriptor(dialogPrototype, "close");

function dialogConfirm() {
  const dialog = document.querySelector("dialog");
  if (!dialog) throw new Error("confirmation dialog was not opened");
  return dialog.querySelector<HTMLButtonElement>('[data-action="confirm"]')!;
}

beforeEach(() => {
  Object.defineProperty(dialogPrototype, "showModal", {
    configurable: true,
    writable: true,
    value: function (this: HTMLElement) {
      this.setAttribute("open", "");
    },
  });
  Object.defineProperty(dialogPrototype, "close", {
    configurable: true,
    writable: true,
    value: function (this: HTMLElement) {
      this.removeAttribute("open");
    },
  });
  mocks.nova.state.settings.confirmStop = true;
  mocks.nova.state.snapshot = { state: "Booting", keepAliveEnabled: false, vmIp: null };
  mocks.nova.state.plan.vmId = 101;
  mocks.nova.state.vmIp = null;
  mocks.nova.state.machine.ip = null;
  mocks.nova.stop.mockReset().mockResolvedValue(undefined);
  for (const fn of Object.values(mocks.toast)) fn.mockReset();
  document.body.innerHTML = "";
});

afterEach(() => {
  document.body.innerHTML = "";
  if (originalShowModal) Object.defineProperty(dialogPrototype, "showModal", originalShowModal);
  else delete dialogPrototype.showModal;
  if (originalClose) Object.defineProperty(dialogPrototype, "close", originalClose);
  else delete dialogPrototype.close;
  vi.restoreAllMocks();
});

describe("stopping the PC after a confirmation", () => {
  it("stops the same PC when the address became known while the question was open", async () => {
    const stopping = requestStop();
    mocks.nova.state.snapshot = {
      state: "Ready",
      keepAliveEnabled: false,
      vmIp: "10.0.0.2",
    };
    mocks.nova.state.vmIp = "10.0.0.2";
    mocks.nova.state.machine.ip = "10.0.0.2";
    dialogConfirm().click();
    await stopping;
    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
  });

  it("says so when a different PC is on after the question", async () => {
    const stopping = requestStop();
    mocks.nova.state.plan.vmId = 202;
    dialogConfirm().click();
    await stopping;
    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(mocks.toast.info).toHaveBeenCalledTimes(1);
  });

  it("does not stop when the PC already turned off while the question was open", async () => {
    const stopping = requestStop();
    mocks.nova.state.snapshot = {
      state: "Idle",
      keepAliveEnabled: false,
      vmIp: null,
    };
    dialogConfirm().click();
    await stopping;
    expect(mocks.nova.stop).not.toHaveBeenCalled();
    expect(mocks.toast.info).toHaveBeenCalledTimes(1);
  });
});

describe("the stop message follows the new state", () => {
  it("says stopped waiting instead of promising 90 seconds when the PC goes straight to Idle", async () => {
    mocks.nova.state.settings.confirmStop = false;
    mocks.nova.state.snapshot = {
      state: "Starting",
      keepAliveEnabled: false,
      vmIp: null,
    };
    mocks.nova.stop.mockImplementation(async () => {
      mocks.nova.state.snapshot = { state: "Idle", keepAliveEnabled: false, vmIp: null };
    });
    await requestStop();
    expect(mocks.toast.ok).toHaveBeenCalledWith("Stopped waiting");
    expect(mocks.toast.ok).toHaveBeenCalledTimes(1);
  });

  it.each([
    ["Starting", "Start cancelled", "Your PC isn't on yet."],
    ["Booting", "Your PC is shutting down", "It shuts down again."],
  ])("asks about the start, not about open work, while the PC is %s", async (state, told, asked) => {
    mocks.nova.state.settings.confirmStop = true;
    mocks.nova.state.snapshot = { state, keepAliveEnabled: false, vmIp: null };
    mocks.nova.stop.mockImplementation(async () => {
      mocks.nova.state.snapshot = { state: "Cooldown", keepAliveEnabled: false, vmIp: null };
    });
    const stopping = requestStop();
    const dialog = document.querySelector("dialog")!;
    expect(dialog.textContent).toContain("Cancel this start?");
    expect(dialog.textContent).toContain(asked);
    dialog.querySelector<HTMLButtonElement>('[data-action="confirm"]')!.click();
    await stopping;
    expect(mocks.toast.ok).toHaveBeenCalledWith(told, "You can start it again in about 90 seconds.");
  });

  it("cancels a numbered place in line while the state shows Booting as a start, not a running PC", async () => {
    mocks.nova.state.settings.confirmStop = true;
    mocks.nova.state.snapshot = { state: "Booting", queuePosition: 3, keepAliveEnabled: false, vmIp: null };
    mocks.nova.stop.mockImplementation(async () => {
      mocks.nova.state.snapshot = { state: "Cooldown", keepAliveEnabled: false, vmIp: null };
    });
    const stopping = requestStop();
    const dialog = document.querySelector("dialog")!;
    expect(dialog.textContent).toContain("Cancel this start?");
    expect(dialog.textContent).toContain("Your PC isn't on yet.");
    expect(dialog.textContent).not.toContain("shuts down again");
    dialog.querySelector<HTMLButtonElement>('[data-action="confirm"]')!.click();
    await stopping;
    expect(mocks.nova.stop).toHaveBeenCalledTimes(1);
    expect(mocks.toast.ok).toHaveBeenCalledWith("Start cancelled", "You can start it again in about 90 seconds.");
  });
});
