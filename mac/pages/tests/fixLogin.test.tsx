import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, useLocation, useNavigate } from "react-router-dom";

const mocks = vi.hoisted(() => ({
  demo: true,
  importSaved: vi.fn(),
  login: vi.fn(),
  sendOtp: vi.fn(),
  loginWithOtp: vi.fn(),
  forgotPassword: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => ({ demo: mocks.demo }),
    nova: {
      importSaved: mocks.importSaved,
      login: mocks.login,
      sendOtp: mocks.sendOtp,
      loginWithOtp: mocks.loginWithOtp,
      forgotPassword: mocks.forgotPassword,
    },
  };
});

import { LoginScreen } from "@/components/nova/screens/LoginScreen";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

function Where() {
  const location = useLocation();
  return <span id="where">{location.pathname}</span>;
}

function Go() {
  const nav = useNavigate();
  return (
    <button id="go-launch" type="button" onClick={() => nav("/launch")}>
      go
    </button>
  );
}

async function renderLogin() {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter initialEntries={["/login"]}>
        <Where />
        <Go />
        <LoginScreen />
      </MemoryRouter>,
    );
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
  for (const fn of Object.values(mocks)) if (typeof fn === "function") fn.mockReset();
  mocks.demo = true;
  mocks.login.mockResolvedValue({});
  mocks.importSaved.mockResolvedValue({});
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

describe("the welcome timer on the sign-in page", () => {
  it("does not leave the page the user moved to while the timer runs", async () => {
    vi.useFakeTimers();
    await renderLogin();
    await click(submitButton());
    expect(document.getElementById("where")?.textContent).toBe("/login");

    await click(document.getElementById("go-launch") as HTMLButtonElement);
    expect(document.getElementById("where")?.textContent).toBe("/launch");

    await act(async () => {
      await vi.advanceTimersByTimeAsync(1000);
    });
    expect(document.getElementById("where")?.textContent).toBe("/launch");
  });
});

describe("sign-in error messages match the action", () => {
  it("names a password failure as a wrong email or password, not an expired saved session", async () => {
    // The words of the engine: "<call> failed. (HTTP <status>): <answer>".
    mocks.login.mockRejectedValueOnce(new Error('login failed. (HTTP 401): {"errors":[{"message":"incorrect"}]}'));
    await renderLogin();
    await click(submitButton());
    const text = container!.textContent ?? "";
    expect(text).toContain("That email or password didn't match. Try again.");
    expect(text).not.toContain("saved session expired");
  });

  it("does not show a raw server error for a 5xx sign-in", async () => {
    mocks.login.mockRejectedValueOnce(new Error("HTTP 502 Bad Gateway"));
    await renderLogin();
    await click(submitButton());
    const text = container!.textContent ?? "";
    expect(text).toContain("Antcloud is having trouble");
    expect(text).not.toContain("Bad Gateway");
    expect(text).not.toContain("HTTP 502");
  });

  it("names a wrong phone code as a wrong code, not a wrong password", async () => {
    mocks.loginWithOtp.mockRejectedValueOnce(new Error("HTTP 401 invalid code"));
    await renderLogin();
    await click(buttonByText("Use a one-time code")!);
    await click(submitButton());
    expect(submitButton().textContent).toContain("Verify code");
    await click(submitButton());
    const text = container!.textContent ?? "";
    expect(text).toContain("That code didn't work. Request a new one.");
    expect(text).not.toContain("That email or password didn't match");
  });

  it("names an invalid phone number as a phone number, not a code", async () => {
    mocks.sendOtp.mockRejectedValueOnce(new Error("Invalid phone number for verification code"));
    await renderLogin();
    await click(buttonByText("Use a one-time code")!);
    await click(submitButton());
    const text = container!.textContent ?? "";
    expect(text).toContain("That phone number didn't look right.");
    expect(text).not.toContain("That code didn't work");
  });
});

describe("someone new", () => {
  const type = async (id: string, value: string) => {
    const field = container!.querySelector<HTMLInputElement>(id)!;
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(field, value);
      field.dispatchEvent(new Event("input", { bubbles: true }));
    });
  };

  it("is told in plain words which box is empty, without asking Antcloud", async () => {
    mocks.demo = false;
    mocks.importSaved.mockRejectedValue(new Error("no saved sign-in"));
    await renderLogin();
    await click(submitButton());
    expect(container!.textContent).toContain("Enter your email address.");
    await type('input[type="email"]', "zoe@example.com");
    await click(submitButton());
    expect(container!.textContent).toContain("Enter your password.");
    expect(mocks.login).not.toHaveBeenCalled();
  });

  it("still reads which address the reset link went to after editing the box", async () => {
    await renderLogin();
    await click([...container!.querySelectorAll<HTMLButtonElement>("button")].find((b) => /forgot/i.test(b.textContent ?? ""))!);
    await type("#au-forgot-email", "zoe@example.com");
    await click(submitButton());
    await type("#au-forgot-email", "someone@example.com");
    expect(container!.textContent).toContain("Reset link sent to zoe@example.com");
  });
});
