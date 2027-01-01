import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";

const mocks = vi.hoisted(() => ({
  demo: true,
  importSaved: vi.fn(),
  login: vi.fn(),
  sendOtp: vi.fn(),
  loginWithOtp: vi.fn(),
  forgotPassword: vi.fn(),
  openSignup: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => ({ demo: mocks.demo, snapshot: { state: "LoggedOut" } }),
    nova: {
      importSaved: mocks.importSaved,
      login: mocks.login,
      sendOtp: mocks.sendOtp,
      loginWithOtp: mocks.loginWithOtp,
      forgotPassword: mocks.forgotPassword,
      openSignup: mocks.openSignup,
    },
  };
});

import { friendlyAuthError, LoginScreen, otpWaitSeconds } from "@/components/nova/screens/LoginScreen";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

async function renderLogin() {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter initialEntries={["/login"]}>
        <LoginScreen />
      </MemoryRouter>,
    );
    await Promise.resolve();
  });
}

const submitButton = () =>
  container!.querySelector<HTMLButtonElement>('button[type="submit"]')!;

const buttonByText = (text: string) =>
  [...container!.querySelectorAll<HTMLButtonElement>("button")].find(
    (b) => b.textContent?.trim() === text,
  );

async function click(el: HTMLButtonElement) {
  await act(async () => {
    el.click();
    await Promise.resolve();
    await Promise.resolve();
  });
}

beforeEach(() => {
  mocks.demo = true;
  for (const fn of Object.values(mocks)) {
    if (typeof fn === "function" && "mockReset" in fn) fn.mockReset();
  }
  mocks.importSaved.mockRejectedValue(new Error("No refresh token is stored. Log in first."));
  mocks.login.mockResolvedValue({});
  mocks.sendOtp.mockResolvedValue(undefined);
  mocks.loginWithOtp.mockResolvedValue({});
  mocks.forgotPassword.mockResolvedValue(undefined);
});

afterEach(() => {
  if (root) act(() => root?.unmount());
  container?.remove();
  root = null;
  container = null;
  document.body.innerHTML = "";
  vi.useRealTimers();
});

describe("sign-in errors and forgot password", () => {
  it("falls back for raw transport errors and shows the forgot error once", async () => {
    expect(friendlyAuthError(new Error("login failed. (HTTP 500): {}"), "x", "password")).toContain("having trouble");
    expect(friendlyAuthError(new Error("login failed. (HTTP 429): {}"), "x", "password")).toContain("Too many tries");
    expect(friendlyAuthError(new Error("login failed. (HTTP 418): {}"), "x", "password")).toBe("x");
    expect(friendlyAuthError(new Error("login failed. (HTTP 504): timeout"), "x", "password")).toContain("having trouble");
    expect(friendlyAuthError(new Error("offline"), "x", "password")).toBe("Antcloud is still starting. Try again in a moment.");

    mocks.forgotPassword.mockRejectedValueOnce(
      new Error("users/forgot-password failed. (HTTP 500): {server reply}"),
    );
    await renderLogin();
    await click(buttonByText("Forgot password?")!);
    await click(submitButton());

    expect(container!.querySelectorAll('[role="alert"]')).toHaveLength(1);
    const text = container!.textContent ?? "";
    expect(text).toContain("Antcloud is having trouble right now.");
    expect(text).not.toContain("HTTP 500");
    expect(text).not.toContain("server reply");
  });
});

describe("one-time code retries", () => {
  it("counts the remaining wait from the end time, never below zero", () => {
    expect(otpWaitSeconds(130_000, 100_000)).toBe(30);
    expect(otpWaitSeconds(130_000, 129_001)).toBe(1);
    expect(otpWaitSeconds(130_000, 130_000)).toBe(0);
    expect(otpWaitSeconds(130_000, 999_000)).toBe(0);
  });

  it("is over at once when the Mac slept through the wait", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-01-01T10:00:00Z"));
    let hidden = false;
    const hiddenSpy = vi.spyOn(document, "hidden", "get").mockImplementation(() => hidden);
    try {
      await renderLogin();
      await click(buttonByText("Use a one-time code")!);
      await click(submitButton());
      expect(mocks.sendOtp).toHaveBeenCalledTimes(1);
      expect(buttonByText("Send a new code")!.disabled).toBe(true);

      hidden = true;
      await act(async () => {
        document.dispatchEvent(new Event("visibilitychange"));
      });
      // The lid closed right after sending and opens eight hours later; no timer ran meanwhile.
      vi.setSystemTime(Date.now() + 8 * 60 * 60_000);
      expect(buttonByText("Send a new code")!.disabled).toBe(true);

      hidden = false;
      await act(async () => {
        document.dispatchEvent(new Event("visibilitychange"));
      });
      expect(buttonByText("Send a new code")!.disabled).toBe(false);
      await click(buttonByText("Send a new code")!);
      expect(mocks.sendOtp).toHaveBeenCalledTimes(2);
    } finally {
      if (root) {
        act(() => root?.unmount());
        root = null;
      }
      container?.remove();
      container = null;
      hiddenSpy.mockRestore();
      vi.useRealTimers();
    }
  });

  it("sends a new code after the wait and resets when the phone number changes", async () => {
    vi.useFakeTimers();
    await renderLogin();
    await click(buttonByText("Use a one-time code")!);
    expect(buttonByText("Use my email and password instead")).toBeTruthy();
    expect(buttonByText("Send a new code")).toBeUndefined();

    await click(submitButton());
    expect(mocks.sendOtp).toHaveBeenCalledTimes(1);
    const resend = buttonByText("Send a new code");
    expect(resend).toBeTruthy();
    expect(resend!.disabled).toBe(true);

    for (let i = 0; i < 30; i += 1) {
      await act(async () => {
        await vi.advanceTimersByTimeAsync(1000);
      });
    }
    expect(buttonByText("Send a new code")!.disabled).toBe(false);
    await click(buttonByText("Send a new code")!);
    expect(mocks.sendOtp).toHaveBeenCalledTimes(2);

    const phone = container!.querySelector<HTMLInputElement>("#au-phone")!;
    await act(async () => {
      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
      setter?.call(phone, "+49 151 9999 8888");
      phone.dispatchEvent(new Event("input", { bubbles: true }));
    });
    expect(submitButton().textContent).toContain("Send code");
    expect(buttonByText("Send a new code")).toBeUndefined();
  });
});

describe("creating an account", () => {
  it("opens the website, which is the only place that makes accounts", async () => {
    await renderLogin();
    expect(container!.textContent).toContain("New to Antcloud?");
    await click(buttonByText("Create an account")!);
    expect(mocks.openSignup).toHaveBeenCalledTimes(1);
  });
});
