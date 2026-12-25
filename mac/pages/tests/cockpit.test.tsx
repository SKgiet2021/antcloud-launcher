import { beforeAll, afterEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { FakeBridge } from "./fakeBridge";

let bridge: FakeBridge;
let NovaApp: ComponentType;
let root: Root | null = null;
let container: HTMLDivElement | null = null;
const tick = (ms = 80) => new Promise((r) => setTimeout(r, ms));

beforeAll(async () => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
});

afterEach(() => {
  if (root && container) act(() => root?.unmount());
  container?.remove();
  container = null;
  root = null;
});

describe("speed test screen through the host bridge", () => {
  it("renders one large download gauge with the host reading and recommendation", async () => {
    bridge.emit("session.planChanged", {
      accountName: "e",
      planName: "Supultimate",
      subscriptionStatus: "active",
      renewDate: "2025-02-01T00:00:00Z",
      totalMinutes: 2400,
      usedMinutes: 1113,
      leftMinutes: 1287,
      daysLeft: 6,
      isNightPlan: false,
      isBasic: false,
      isPaid: true,
    });
    bridge.emit("session.snapshotChanged", {
      state: "Idle",
      vmIp: null,
      queuePosition: null,
      timeLeftMinutes: null,
      error: null,
      keepAliveEnabled: false,
      updatedAt: "2025-01-01T10:00:00Z",
    });
    bridge.responses.set("speedtest.status", {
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
    });

    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    await act(async () => {
      window.location.hash = "#/speedtest";
      root!.render(<NovaApp />);
      await tick(200);
    });

    // The redesigned screen has ONE download gauge as the hero, not five dials.
    expect(document.querySelectorAll(".st-gauge").length).toBe(1);
    expect(document.querySelectorAll(".cockpit-instrument").length).toBe(0);

    const gauge = document.querySelector(".st-gauge");
    expect(gauge).toBeTruthy();
    const fill = gauge!.querySelector(".st-fill");
    expect(fill, "a reading must draw a lit arc").toBeTruthy();
    expect(fill!.getAttribute("d")).toMatch(/^M [\d.-]+ [\d.-]+ A 132 132/);
    expect(gauge!.querySelector(".st-needle")).toBeTruthy();
    expect(gauge!.textContent).toContain("355");

    expect(document.body.textContent).toContain("Stream at 1080p, 120 fps, 50 Mbps");
    expect(document.body.textContent).toContain("Ping goes to Antcloud's server; speed goes to Cloudflare.");
  });
});
