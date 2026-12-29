import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import type { SpeedTestProgress, SpeedTestResult } from "@/bridge/types";
import { MockSessionController, type NovaState } from "@/lib/nova/mockController";

const mocks = vi.hoisted(() => ({
  state: {} as Record<string, any>,
  nova: {
    setSettings: vi.fn(),
    runSpeedTest: vi.fn(),
    lastSpeedTest: vi.fn(),
    cancelSpeedTest: vi.fn(),
  },
}));

vi.mock("@/lib/nova/useNova", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/nova/useNova")>();
  return { ...actual, useNova: () => mocks.state, nova: mocks.nova };
});

import {
  SpeedtestScreen,
  DOWNLOAD_MAX_MBPS,
  GAUGE_C,
  GAUGE_R,
  GAUGE_SPAN,
  GAUGE_START,
  gaugeAngle,
  gaugeNorm,
} from "@/components/nova/screens/SpeedtestScreen";

let baseState: NovaState;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

const tick = (ms = 60) => new Promise((resolve) => setTimeout(resolve, ms));

function completed(overrides: Partial<SpeedTestResult> = {}): SpeedTestResult {
  return {
    latencyMs: 56,
    latencyMinMs: 45,
    latencyMaxMs: 76,
    jitterMs: 9.7,
    lossPercent: 0,
    downloadMbps: 355,
    uploadMbps: 11,
    samples: [56, 52, 60],
    suggested: {
      bitrateKbps: 50000,
      resolution: "1080",
      fps: 120,
      thinUpload: false,
      downloadHeadroomKbps: 305000,
    },
    verdict: "excellent",
    completedAt: new Date().toISOString(),
    ...overrides,
  };
}

async function renderScreen(): Promise<HTMLDivElement> {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root!.render(
      <MemoryRouter>
        <SpeedtestScreen />
      </MemoryRouter>,
    );
    await tick();
  });
  return container;
}

async function clickButton(label: string): Promise<HTMLButtonElement> {
  const button = [...document.querySelectorAll("button")].find(
    (candidate) => candidate.textContent?.trim() === label,
  );
  expect(button, `button "${label}"`).toBeTruthy();
  await act(async () => {
    button!.click();
    await tick();
  });
  return button as HTMLButtonElement;
}

function angleOf(x: number, y: number): number {
  return ((Math.atan2(GAUGE_C - y, x - GAUGE_C) * 180) / Math.PI + 360) % 360;
}

beforeAll(() => {
  const controller = new MockSessionController();
  baseState = controller.state;
  controller.dispose();
});

beforeEach(() => {
  for (const fn of Object.values(mocks.nova)) fn.mockReset();
  mocks.state = {
    ...baseState,
    snapshot: { ...baseState.snapshot, state: "Idle" },
    machine: { ...baseState.machine },
    plan: baseState.plan,
    settings: { ...baseState.settings },
  };
  mocks.nova.lastSpeedTest.mockResolvedValue(null);
});

afterEach(async () => {
  if (root) {
    await act(async () => {
      root?.unmount();
    });
    root = null;
  }
  container?.remove();
  container = null;
  document.body.innerHTML = "";
});

describe("speed test gauge mapping", () => {
  it("draws the fill arc, ticks and needle on one sqrt mapping", async () => {
    mocks.nova.lastSpeedTest.mockResolvedValue(completed({ downloadMbps: 25 }));
    const view = await renderScreen();

    // sqrt(25) / sqrt(100) = 0.5 of the 270 degree span.
    expect(gaugeNorm(25, DOWNLOAD_MAX_MBPS)).toBeCloseTo(0.5, 5);
    const expectedAngle = GAUGE_START - GAUGE_SPAN * 0.5;
    expect(gaugeAngle(25, DOWNLOAD_MAX_MBPS)).toBeCloseTo(expectedAngle, 5);

    const fill = view.querySelector(".st-fill");
    expect(fill).toBeTruthy();
    const match = fill!
      .getAttribute("d")!
      .match(/^M ([\d.-]+) ([\d.-]+) A ([\d.]+) [\d.]+ 0 [01] 1 ([\d.-]+) ([\d.-]+)$/);
    expect(match, "a fill arc must be a real arc path").toBeTruthy();
    expect(Number(match![3])).toBe(GAUGE_R);
    const arcAngle = angleOf(Number(match![4]), Number(match![5]));

    const needle = view.querySelector(".st-needle")!;
    const needleAngle = angleOf(
      Number(needle.getAttribute("x2")),
      Number(needle.getAttribute("y2")),
    );
    expect(arcAngle).toBeCloseTo(expectedAngle, 1);
    expect(needleAngle).toBeCloseTo(arcAngle, 1);

    const tick = view.querySelector('g[data-tick="25"] line')!;
    const tickAngle = angleOf(
      Number(tick.getAttribute("x2")),
      Number(tick.getAttribute("y2")),
    );
    expect(tickAngle).toBeCloseTo(expectedAngle, 1);
  });
});

describe("speed test screen", () => {
  it("renders one hero download gauge, a plain recommendation and compact metrics", async () => {
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        verdict: "excellent",
        suggested: {
          bitrateKbps: 20000,
          resolution: "1080",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 335000,
        },
      }),
    );
    const view = await renderScreen();

    expect(view.querySelectorAll(".st-gauge").length).toBe(1);
    expect(view.querySelectorAll(".cockpit-instrument").length).toBe(0);

    // Excellent copy must follow the suggestion (60 fps here, not 120).
    expect(view.textContent).toContain("1080p at 60 fps");
    expect(view.textContent).not.toContain("120 fps");

    expect(view.textContent).toContain("Stream at 1080p, 60 fps, 20 Mbps");
    expect(view.querySelector(".st-recommend-line")?.textContent).toBe(
      "Stream at 1080p, 60 fps, 20 Mbps",
    );
    expect(view.querySelector(".st-apply-row button")?.textContent).toBe("Use this setting");
    // The recommendation is the focus after a run: Apply is the only primary action.
    expect(view.querySelectorAll(".btn-primary")).toHaveLength(1);
    expect(view.querySelector(".btn-primary")?.textContent).toBe("Use this setting");

    const metrics = [...view.querySelectorAll(".st-metric")];
    expect(metrics).toHaveLength(4);
    expect(metrics.map((m) => m.querySelector(".st-metric-lab")?.textContent)).toEqual([
      "Ping",
      "Ping changes by",
      "Lost data",
      "Upload",
    ]);

    expect(view.textContent).toContain("Ping goes to Antcloud's server; speed goes to Cloudflare.");
  });

  it("shows a clear empty state before the first run", async () => {
    const view = await renderScreen();

    expect(view.textContent).toContain("See what this connection can stream.");
    expect(view.textContent).toContain("Start test");
    expect(view.querySelectorAll(".btn-primary")).toHaveLength(1);
    expect(view.querySelector(".page-actions .btn-primary")?.textContent).toBe("Start test");
    expect(view.textContent).toContain("Usually about 20 seconds, up to 64 seconds");
    expect(view.querySelector(".st-gauge-readout")?.textContent).toContain("\u2014");
  });

  it("shows the live leg and number while running, keeps the others quiet, and ignores late results after cancel", async () => {
    let onProgress: ((progress: SpeedTestProgress) => void) | undefined;
    let resolveRun!: (result: SpeedTestResult | null) => void;
    mocks.nova.runSpeedTest.mockImplementation((progress?: (p: SpeedTestProgress) => void) => {
      onProgress = progress;
      return new Promise<SpeedTestResult | null>((resolve) => {
        resolveRun = resolve;
      });
    });

    const view = await renderScreen();
    await clickButton("Start test");
    expect(mocks.nova.runSpeedTest).toHaveBeenCalledTimes(1);
    expect(view.querySelectorAll(".btn-primary")).toHaveLength(1);
    expect(view.querySelector(".page-actions .btn-primary")?.textContent).toBe("Cancel");

    await act(async () => {
      onProgress?.({ stage: "download", fraction: 0.5, detail: "12.0 MB \u00b7 40.0 Mbps" });
      await tick(20);
    });
    expect(view.textContent).toContain("Measuring download");
    expect(view.textContent).toContain("40.0 Mbps");
    expect(view.querySelector(".st-gauge-readout")?.textContent).toContain("40");
    expect(view.querySelectorAll(".st-metric[data-quiet]")).toHaveLength(4);

    await act(async () => {
      onProgress?.({ stage: "upload", fraction: 0.4, detail: "0.6 MB \u00b7 12.4 Mbps" });
      await tick(20);
    });
    expect(view.textContent).toContain("Measuring upload");
    expect(view.textContent).toContain("12.4 Mbps");
    expect(view.querySelector(".st-metric[data-active]")?.textContent).toContain("Upload");
    expect(view.querySelectorAll(".st-metric[data-quiet]")).toHaveLength(3);

    await clickButton("Cancel");
    expect(mocks.nova.cancelSpeedTest).toHaveBeenCalledTimes(1);

    await act(async () => {
      onProgress?.({ stage: "download", fraction: 0.8, detail: "9.9 Mbps" });
      await tick(20);
    });
    expect(view.textContent).not.toContain("Measuring download");
    expect(view.textContent).not.toContain("9.9 Mbps");

    await act(async () => {
      resolveRun(completed());
      await tick(30);
    });
    expect(view.querySelector(".st-recommend-line")).toBeNull();
  });

  it("rests the elapsed timer while hidden and is right again when the window is back", async () => {
    let hidden = false;
    const hiddenSpy = vi.spyOn(document, "hidden", "get").mockImplementation(() => hidden);
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-01-01T10:00:00Z"));
    mocks.nova.runSpeedTest.mockImplementation(
      () => new Promise<SpeedTestResult | null>(() => {}),
    );
    try {
      container = document.createElement("div");
      document.body.appendChild(container);
      root = createRoot(container);
      await act(async () => {
        root!.render(
          <MemoryRouter>
            <SpeedtestScreen />
          </MemoryRouter>,
        );
        await vi.advanceTimersByTimeAsync(0);
      });
      const start = [...container.querySelectorAll("button")].find(
        (button) => button.textContent?.trim() === "Start test",
      );
      expect(start).toBeTruthy();
      await act(async () => {
        start!.click();
        await vi.advanceTimersByTimeAsync(0);
      });
      expect(container.textContent).toContain("0 s so far");

      await act(async () => {
        await vi.advanceTimersByTimeAsync(1000);
      });
      expect(container.textContent).toContain("1 s so far");

      hidden = true;
      await act(async () => {
        document.dispatchEvent(new Event("visibilitychange"));
        await vi.advanceTimersByTimeAsync(60_000);
      });
      expect(container.textContent).toContain("1 s so far");

      hidden = false;
      await act(async () => {
        document.dispatchEvent(new Event("visibilitychange"));
        await vi.advanceTimersByTimeAsync(0);
      });
      expect(container.textContent).toContain("61 s so far");
    } finally {
      if (root) {
        await act(async () => {
          root?.unmount();
        });
        root = null;
      }
      container?.remove();
      container = null;
      hiddenSpy.mockRestore();
      vi.useRealTimers();
    }
  });

  it("cancels a running test when the screen unmounts", async () => {
    mocks.nova.runSpeedTest.mockImplementation(
      () => new Promise<SpeedTestResult | null>(() => {}),
    );
    await renderScreen();
    await clickButton("Start test");
    expect(mocks.nova.runSpeedTest).toHaveBeenCalledTimes(1);

    await act(async () => {
      root?.unmount();
      root = null;
      await tick(10);
    });
    expect(mocks.nova.cancelSpeedTest).toHaveBeenCalledTimes(1);
  });

  it.each(["Connecting", "Streaming"])(
    "refuses to start with a clear message while the stream is %s",
    async (state) => {
      mocks.state = {
        ...mocks.state,
        snapshot: { ...mocks.state.snapshot, state },
      };
      const view = await renderScreen();

      expect(view.textContent).toContain("You can't test while a stream is open");
      await clickButton("Start test");
      expect(mocks.nova.runSpeedTest).not.toHaveBeenCalled();
      expect(view.textContent).toContain("Not started. Close the stream first");
    },
  );

  it("saves preset Custom, resolution, fps and bitrate in one call and confirms", async () => {
    let resolveSave!: (ok: boolean) => void;
    mocks.nova.setSettings.mockImplementation(
      () =>
        new Promise<boolean>((resolve) => {
          resolveSave = resolve;
        }),
    );
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        verdict: "good",
        suggested: {
          bitrateKbps: 20000,
          resolution: "1080",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 335000,
        },
      }),
    );
    const view = await renderScreen();

    const applyButton = await clickButton("Use this setting");
    expect(mocks.nova.setSettings).toHaveBeenCalledTimes(1);
    expect(mocks.nova.setSettings.mock.calls[0][0]).toEqual({
      preset: "Custom",
      resolution: "P1080",
      fps: 60,
      bitrateKbps: 20000,
    });
    // Apply must wait for the host's Promise<boolean> before confirming.
    expect(applyButton.disabled).toBe(true);
    expect(view.textContent).toContain("Saving…");
    expect(view.textContent).not.toContain("Saved. Your next stream uses it.");

    await act(async () => {
      resolveSave(true);
      await tick();
    });
    expect(applyButton.disabled).toBe(false);
    expect(view.textContent).toContain("Saved. Your next stream uses it.");
  });

  it("shows the failure when the host does not confirm the save", async () => {
    mocks.nova.setSettings.mockResolvedValue(false);
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        verdict: "good",
        suggested: {
          bitrateKbps: 20000,
          resolution: "1080",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 335000,
        },
      }),
    );
    const view = await renderScreen();

    await clickButton("Use this setting");
    expect(mocks.nova.setSettings).toHaveBeenCalledTimes(1);
    expect(view.textContent).toContain("Couldn't save it. Try again.");
    expect(view.textContent).not.toContain("Saved. Your next stream uses it.");
  });

  it("maps a 720p suggestion to P720 when applying", async () => {
    mocks.nova.setSettings.mockResolvedValue(true);
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        downloadMbps: 12,
        uploadMbps: 10,
        verdict: "slow",
        suggested: {
          bitrateKbps: 5000,
          resolution: "720",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 7000,
        },
      }),
    );
    const view = await renderScreen();

    await clickButton("Use this setting");
    expect(mocks.nova.setSettings).toHaveBeenCalledTimes(1);
    expect(mocks.nova.setSettings.mock.calls[0][0]).toEqual({
      preset: "Custom",
      resolution: "P720",
      fps: 60,
      bitrateKbps: 5000,
    });
  });

  it("shows the failure when saving rejects", async () => {
    mocks.nova.setSettings.mockRejectedValue(new Error("host rejected settings"));
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        verdict: "good",
        suggested: {
          bitrateKbps: 20000,
          resolution: "1080",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 335000,
        },
      }),
    );
    const view = await renderScreen();

    await clickButton("Use this setting");
    expect(view.textContent).toContain("Couldn't save it. Try again.");
    expect(view.textContent).not.toContain("Saved. Your next stream uses it.");
  });

  it("shows an upload failure without hiding the recommendation", async () => {
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        verdict: "good",
        uploadMbps: null,
        uploadError: "upload timed out",
        suggested: {
          bitrateKbps: 20000,
          resolution: "1080",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 335000,
        },
      }),
    );
    const view = await renderScreen();

    expect(view.textContent).toContain("Comfortable for 1080p at 60 fps.");
    expect(view.textContent).toContain("Upload could not be measured (upload timed out).");
    expect(view.querySelector(".st-metric-note")?.textContent).toBe("not measured");
    expect(view.textContent).toContain("Stream at 1080p, 60 fps, 20 Mbps");
  });

  it("says when the 5 Mbps fallback is above what the line holds", async () => {
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        downloadMbps: 3,
        uploadMbps: 10,
        verdict: "below-minimum",
        suggested: {
          bitrateKbps: 5000,
          resolution: "720",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 0,
          exceedsLine: true,
        } as SpeedTestResult["suggested"],
      }),
    );
    const view = await renderScreen();

    expect(view.textContent).toContain("Too slow");
    expect(view.textContent).toContain("Your connection may not hold 5 Mbps");
    expect(view.textContent).toContain("Lowest setting there is");
    expect(view.textContent).not.toContain("Enough to stream");
  });

  it("shows a download failure as incomplete instead of unreachable", async () => {
    mocks.nova.lastSpeedTest.mockResolvedValue(
      completed({
        downloadMbps: null,
        downloadError: "download blocked",
        verdict: "incomplete",
        suggested: {
          bitrateKbps: 5000,
          resolution: "720",
          fps: 60,
          thinUpload: false,
          downloadHeadroomKbps: 0,
          exceedsLine: true,
        } as SpeedTestResult["suggested"],
      }),
    );
    const view = await renderScreen();

    expect(view.textContent).toContain("Not finished");
    expect(view.textContent).toContain("Download could not be measured");
    expect(view.textContent).not.toContain("No answer");
    expect(view.querySelector(".st-recommend-line")).toBeNull();
  });
});
