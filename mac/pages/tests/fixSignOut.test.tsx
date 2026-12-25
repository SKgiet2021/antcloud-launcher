import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, type ReactNode } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  nova: { logout: vi.fn() },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova };
});

import { SettingsScreen } from "@/components/nova/screens/SettingsScreen";
import { toast } from "@/lib/nova/useNova";

const dialogPrototype = (window.HTMLDialogElement ?? window.HTMLElement).prototype as {
  showModal?: () => void;
  close?: () => void;
};
const originalShowModal = Object.getOwnPropertyDescriptor(dialogPrototype, "showModal");
const originalClose = Object.getOwnPropertyDescriptor(dialogPrototype, "close");

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 30) => new Promise((resolve) => setTimeout(resolve, ms));

beforeEach(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
  mocks.state = {
    ...baseState,
    demo: false,
    snapshot: { ...baseState.snapshot, state: "Streaming" },
    plan: {
      planName: "Pro",
      isPaid: true,
      leftMinutes: 120,
      totalMinutes: 2400,
      usedMinutes: 100,
      accountName: "Ada",
      accountLastName: "Lovelace",
      accountEmail: "ada@example.test",
      accountLocation: "London",
      emailVerified: true,
      accountInactive: false,
      vmId: 7,
      subscriptionStatus: "active",
      renewDate: "2026-01-01T00:00:00Z",
      daysLeft: 6,
      isNightPlan: false,
      isBasic: false,
    },
    recent: [],
    archive: [],
    now: new Date("2026-12-22T12:00:00Z"),
  };
  mocks.nova.logout.mockReset().mockResolvedValue(undefined);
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
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  document.body.innerHTML = "";
  if (originalShowModal) Object.defineProperty(dialogPrototype, "showModal", originalShowModal);
  else delete dialogPrototype.showModal;
  if (originalClose) Object.defineProperty(dialogPrototype, "close", originalClose);
  else delete dialogPrototype.close;
});

async function render(node: ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(node);
    await tick();
  });
}

async function click(label: string) {
  const button = [...document.querySelectorAll("button")].find(
    (b) => b.textContent?.trim() === label,
  );
  expect(button, `button ${label}`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
}

describe("signing out while the PC is on", () => {
  it("asks before signing out and stopping the PC", async () => {
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await click("Account");
    await click("Sign out");
    const dialog = document.querySelector("dialog");
    expect(dialog, "sign out confirmation").toBeTruthy();
    expect(dialog?.textContent).toContain("Sign out and stop your PC?");
    expect(mocks.nova.logout).not.toHaveBeenCalled();

    await act(async () => {
      dialog!.querySelector<HTMLButtonElement>('[data-action="cancel"]')!.click();
      await tick();
    });
    expect(mocks.nova.logout).not.toHaveBeenCalled();

    await click("Sign out");
    await act(async () => {
      document.querySelector<HTMLButtonElement>('dialog [data-action="confirm"]')!.click();
      await tick();
    });
    expect(mocks.nova.logout).toHaveBeenCalledTimes(1);
  });

  it("shows that it is signing out, and says so when that fails", async () => {
    mocks.state.snapshot = { ...mocks.state.snapshot, state: "Idle" };
    let fail: (reason: Error) => void = () => {};
    mocks.nova.logout.mockReturnValue(new Promise((_, reject) => (fail = reject)));
    const error = vi.spyOn(toast, "error").mockReturnValue(0);
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await click("Account");
    await click("Sign out");
    await click("Signing out…");
    expect(mocks.nova.logout).toHaveBeenCalledTimes(1);

    await act(async () => {
      fail(new Error("unknown"));
      await tick();
    });
    expect(error).toHaveBeenCalledWith("Not signed out", "Try again.");
    expect([...document.querySelectorAll("button")].some((b) => b.textContent === "Sign out")).toBe(true);
    error.mockRestore();
  });
});

describe("the reset date on the account page", () => {
  const row = async (resetAt: Date | null) => {
    mocks.state = { ...mocks.state, now: new Date(2026, 11, 22, 23, 0), resetAt };
    await render(
      <MemoryRouter>
        <SettingsScreen />
      </MemoryRouter>,
    );
    await click("Account");
    const title = [...document.querySelectorAll(".set-row b")].find((b) => b.textContent === "Resets");
    return title!.closest(".set-row")!.textContent;
  };

  // The number the host sent with the plan (6) is as old as the last sign-in.
  it.each([
    [new Date(2026, 11, 22, 23, 30), "ResetsTodayTue 22 Dec"],
    [new Date(2026, 11, 23, 0, 30), "ResetsTomorrowWed 23 Dec"],
    [new Date(2026, 11, 25, 9, 0), "Resets3 days from nowFri 25 Dec"],
    [new Date(2026, 11, 20, 9, 0), "ResetsSun 20 Dec"],
    [null, "ResetsNot reported"],
  ])("counts from today (%s)", async (resetAt, text) => {
    expect(await row(resetAt)).toBe(text);
  });
});
