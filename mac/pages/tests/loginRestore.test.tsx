import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";

const mocks = vi.hoisted(() => ({
  importSaved: vi.fn(),
  login: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => ({ demo: false, snapshot: { state: "LoggedOut" } }),
    nova: { importSaved: mocks.importSaved, login: mocks.login },
  };
});

import { LoginScreen } from "@/components/nova/screens/LoginScreen";

let root: Root;
let box: HTMLDivElement;

beforeEach(async () => {
  vi.useFakeTimers();
  mocks.importSaved.mockReset();
  mocks.login.mockReset();
  box = document.body.appendChild(document.createElement("div"));
  root = createRoot(box);
});

afterEach(async () => {
  await act(async () => root.unmount());
  box.remove();
  vi.useRealTimers();
});

async function show() {
  await act(async () =>
    root.render(
      <MemoryRouter initialEntries={["/login"]}>
        <Routes>
          <Route path="/login" element={<LoginScreen />} />
          <Route path="/" element={<p>home page</p>} />
        </Routes>
      </MemoryRouter>,
    ),
  );
}
const pass = (ms: number) => act(async () => void (await vi.advanceTimersByTimeAsync(ms)));

describe("the saved sign-in on the sign-in page", () => {
  it("opens the app by itself once the internet is back", async () => {
    mocks.importSaved.mockRejectedValue(new Error("network: the service could not be reached"));
    await show();
    await pass(300);
    expect(box.textContent).toContain("You are still signed in");
    expect(box.textContent).not.toContain("network:");

    await pass(5000);
    expect(mocks.importSaved).toHaveBeenCalledTimes(2);

    mocks.importSaved.mockResolvedValue({});
    await pass(5000);
    await pass(1000);
    expect(box.textContent).toBe("home page");
    await pass(20000);
    expect(mocks.importSaved).toHaveBeenCalledTimes(3);
  });

  it("keeps trying while the engine is still starting", async () => {
    mocks.importSaved.mockRejectedValue(new Error("offline"));
    await show();
    await pass(300);
    expect(box.textContent).toContain("You are still signed in");
    expect(box.textContent).not.toContain("offline");
    await pass(5000);
    expect(mocks.importSaved).toHaveBeenCalledTimes(2);
  });

  it("asks once and explains when macOS did not allow the Keychain", async () => {
    mocks.importSaved.mockRejectedValue(new Error("Keychain access was not allowed (error -128)."));
    await show();
    await pass(300);
    expect(box.textContent).toContain("choose Always Allow");
    await pass(30000);
    expect(mocks.importSaved).toHaveBeenCalledTimes(1);
  });

  it("just shows the form when nothing is saved", async () => {
    mocks.importSaved.mockRejectedValue(new Error("No refresh token is stored. Log in first."));
    await show();
    await pass(30000);
    expect(mocks.importSaved).toHaveBeenCalledTimes(1);
    expect(box.querySelector(".au-note, .au-err")).toBeNull();
  });
});
