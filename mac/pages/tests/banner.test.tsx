import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  pushToast: vi.fn(),
  dismissToast: vi.fn(),
  nova: {
    setFlag: vi.fn(),
    openUpdate: vi.fn(),
    runUpdate: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return {
    ...actual,
    useNova: () => mocks.state,
    useToasts: () => [],
    pushToast: mocks.pushToast,
    dismissToast: mocks.dismissToast,
    nova: mocks.nova,
  };
});

import { Chrome } from "@/components/nova/Chrome";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 50) => new Promise((resolve) => setTimeout(resolve, ms));

type StatePatch = Partial<Omit<NovaState, "flags" | "client">> & {
  flags?: Partial<NovaState["flags"]>;
  client?: Partial<NovaState["client"]>;
};

async function cleanupRender() {
  if (root) {
    await act(async () => {
      root?.unmount();
    });
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
}

async function render() {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(<Chrome />);
    await tick();
  });
}

async function patchState(patch: StatePatch) {
  const { flags, client, ...rest } = patch;
  mocks.state = {
    ...mocks.state,
    ...rest,
    flags: { ...mocks.state.flags, ...flags },
    client: { ...mocks.state.client, ...client },
  };
  await act(async () => {
    root!.render(<Chrome />);
    await tick();
  });
}

async function clickButton(label: string) {
  const button = [...document.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );
  expect(button, `button "${label}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
}

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  localStorage.clear();
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  mocks.pushToast.mockReset();
  mocks.dismissToast.mockReset();
  mocks.state = {
    ...baseState,
    demo: false,
    maintenanceMessage: null,
    maintenanceStartTime: null,
    flags: { ...baseState.flags, maintenance: "none", updateAvailable: false },
    client: {
      ...baseState.client,
      version: "1.4.2",
      latestVersion: "2.0.0",
      updating: false,
      updateProgress: null,
    },
    snapshot: { ...baseState.snapshot },
  };
});

afterEach(async () => {
  await cleanupRender();
});

describe("maintenance banner", () => {
  it("opts into an in-app notification and clears it after one resolution toast", async () => {
    mocks.state.flags.maintenance = "partial";
    await render();

    expect(document.body.textContent).not.toContain("6 of 14 hosts");
    await clickButton("Tell me when it's over");

    expect(mocks.pushToast).not.toHaveBeenCalled();
    expect(document.body.textContent).toContain("We'll tell you");

    await patchState({ flags: { maintenance: "none" } });
    expect(mocks.pushToast).toHaveBeenCalledTimes(1);
    expect(mocks.pushToast).toHaveBeenCalledWith(
      expect.objectContaining({
        kind: "ok",
        title: "Maintenance is over",
      }),
    );
    expect(document.body.textContent).not.toContain("Partly in maintenance");

    await patchState({ flags: { maintenance: "partial" } });
    expect(document.body.textContent).toContain("Tell me when it's over");
    expect(document.body.textContent).not.toContain("We'll tell you");

    await patchState({ flags: { maintenance: "none" } });
    expect(mocks.pushToast).toHaveBeenCalledTimes(1);
  });

  it("uses a host maintenance message and a truthful generic fallback", async () => {
    mocks.state.flags.maintenance = "partial";
    await render();

    expect(document.body.textContent).toContain(
      "Fewer PCs may be available",
    );
    expect(document.body.textContent).not.toContain("6 of 14 hosts");

    await patchState({ maintenanceMessage: "India maintenance window in progress." });
    expect(document.body.textContent).toContain("India maintenance window in progress.");
    expect(document.body.textContent).not.toContain("6 of 14 hosts");
  });
});

describe("update banner", () => {
  it("opens the host update page with honest real-host copy", async () => {
    mocks.state.flags.updateAvailable = true;
    await render();

    const text = document.body.textContent ?? "";
    expect(text).toContain("Update available");
    expect(text).toContain("Antcloud released 2.0.0, you have 1.4.2. It has not been tested with your version of the app.");
    expect(text).not.toContain("stream protocol 5");
    expect(text).not.toContain("faster pairing");

    await clickButton("Open update page");
    expect(mocks.nova.openUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.runUpdate).not.toHaveBeenCalled();
  });

  it("preserves demo update progression", async () => {
    mocks.state.demo = true;
    mocks.state.flags.updateAvailable = true;
    mocks.state.client = {
      ...mocks.state.client,
      version: "1.4.2",
      latestVersion: "1.5.0",
    };
    await render();

    expect(document.body.textContent).toContain("Antcloud 1.5.0 is out");
    await clickButton("Update");
    expect(mocks.nova.runUpdate).toHaveBeenCalledTimes(1);
    expect(mocks.nova.openUpdate).not.toHaveBeenCalled();
  });
});