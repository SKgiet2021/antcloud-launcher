import { beforeAll, afterEach, describe, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import type { ComponentType } from "react";
import { ERRORS } from "@/lib/nova/errors";
import { FakeBridge } from "./fakeBridge";

/* ————————————————————————————————————————————————————————————————————————————
   Every route renders in HOST mode with empty/unknown host data, driven
   entirely through the bridge (window.nova + ?bridge=host, the real
   detection path). No mock internals anywhere.
   ———————————————————————————————————————————————————————————————————————————— */

let bridge: FakeBridge;
let NovaApp: ComponentType;
let root: Root | null = null;
let container: HTMLDivElement | null = null;

beforeAll(async () => {
  bridge = new FakeBridge();
  (window as unknown as { nova: FakeBridge }).nova = bridge;
  window.history.replaceState(null, "", "/?bridge=host");
  ({ default: NovaApp } = await import("@/components/nova/NovaApp"));
});

afterEach(() => {
  if (root && container) {
    act(() => root?.unmount());
  }
  container?.remove();
  container = null;
  root = null;
});

const tick = (ms = 60) => new Promise((r) => setTimeout(r, ms));

async function waitForText(expected: string): Promise<void> {
  for (let attempt = 0; attempt < 200; attempt += 1) {
    if ((container?.textContent ?? "").includes(expected)) return;
    await act(async () => {
      await new Promise<void>((resolve) => setTimeout(resolve, 10));
    });
  }
  throw new Error(`Timed out waiting for ${JSON.stringify(expected)}`);
}

async function renderAt(hash: string, expectedText?: string): Promise<string> {
  // Unmount any previous instance: a second renderAt inside one test used to
  // leave the first app mounted, so document.body held two copies and
  // assertions matched text from a stale tree.
  if (root && container) {
    act(() => root?.unmount());
    container.remove();
    root = null;
    container = null;
  }
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  if (expectedText) {
    await act(async () => {
      window.location.hash = hash;
      root!.render(<NovaApp />);
    });
    await waitForText(expectedText);
  } else {
    await act(async () => {
      window.location.hash = hash;
      root!.render(<NovaApp />);
      await tick();
    });
    // second flush so other lazy screens resolve
    await act(async () => {
      await tick(140);
    });
  }
  return container.textContent ?? "";
}

async function clickTab(label: string): Promise<void> {
  await act(async () => {
    const btn = [...document.querySelectorAll("button")].find((b) => b.textContent?.trim() === label);
    btn?.click();
    await tick();
  });
}

async function pressNativeBack(): Promise<void> {
  await act(async () => {
    window.dispatchEvent(new Event("nova-native-back"));
    await tick();
  });
}

let snapshotTimestamp = Date.now();

function nextSnapshotTimestamp(): string {
  snapshotTimestamp += 1000;
  return new Date(snapshotTimestamp).toISOString();
}

function pushSnap(s: Record<string, unknown>) {
  bridge.emit("session.snapshotChanged", {
    vmIp: null,
    queuePosition: null,
    timeLeftMinutes: null,
    error: null,
    keepAliveEnabled: false,
    ...s,
    updatedAt: nextSnapshotTimestamp(),
  });
}

const idlePlan = {
  accountName: "Ethernet",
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
};

describe("all routes render in host mode (empty/unknown host data)", () => {
  it("login renders with real copy", async () => {
    pushSnap({ state: "LoggedOut" });
    const text = await renderAt("#/login", "Sign in to Antcloud");
    expect(text).toContain("Sign in to Antcloud");
  });

  it("native title-bar back returns from stream settings to the ready screen", async () => {
    pushSnap({ state: "Ready" });
    await renderAt("#/launch");
    expect(container?.textContent).toContain("Your PC is ready");

    await clickTab("More settings");
    expect(window.location.hash).toBe("#/stream-settings");

    await pressNativeBack();
    expect(window.location.hash).toBe("#/launch");
    expect(container?.textContent).toContain("Your PC is ready");
  });

  it("native back does not leave the dashboard", async () => {
    pushSnap({ state: "Idle" });
    await renderAt("#/");
    await pressNativeBack();
    expect(window.location.hash).toBe("#/");
  });

  it("home dashboard renders from plan events", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    const text = await renderAt("#/");
    // 1287 minutes read as hours, the way people count play time.
    expect(text).toContain("left of 40h");
    expect(document.querySelector(".odo-time")?.getAttribute("aria-label") ?? text).toMatch(/21\s?h(ours)?,? 27\s?m/);
    expect(text).toContain("Ethernet's Gaming RIG");
  });

  it("launch renders while starting", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Starting" });
    const text = await renderAt("#/launch");
    expect(text.length).toBeGreaterThan(40);
  });

  it("stream settings renders", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    const text = await renderAt("#/stream-settings");
    expect(text.length).toBeGreaterThan(40);
  });

  it("streaming renders from snapshot + stream status", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Streaming", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    const text = await renderAt("#/streaming");
    expect(text).toContain("Hide stream, keep PC on");
    expect(text).toContain("Waiting for the first numbers from the stream.");
    expect(text).toContain("All numbers");
    // Screenshots are independent of an active recording.
    expect(text).toContain("Screenshot");
  });

  it("streaming link uses the Moonlight good/poor status", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Streaming", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await renderAt("#/streaming");
    await act(async () => {
      bridge.emit("session.streamStatusChanged", {
        incomingFps: 118.8,
        decodingFps: 118.7,
        latencyMs: 14,
        latencyVarianceMs: 2,
        bitrateKbps: 30000,
        audioChannels: 2,
        videoWidth: 1920,
        videoHeight: 1080,
        videoFps: 120,
        firstVideoPacket: true,
        connectionStatus: 0,
      });
      await tick();
    });
    const text = container?.textContent ?? "";
    expect(text).toContain("The stream is running well.");
    expect(text).toContain("LinkGood");
    expect(text).toContain("119 fps");
    expect(text).not.toContain("offline");
  });

  it("settings has recording and screenshot controls", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    await renderAt("#/settings");
    await clickTab("Recording");
    const text = container?.textContent ?? "";
    expect(text).toContain("Frame rate");
    expect(text).toContain("Quality, Mbps");
    expect(text).toContain("Screenshots as");
    expect(text).toContain("Record my microphone");
  });

  it("the streaming page shows recording time, quality and machine load", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Streaming", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    bridge.emit("recording.changed", {
      state: "Recording",
      elapsedMs: 65_000,
      width: 1920,
      height: 1080,
      fps: 120,
      bitrateKbps: 25_000,
      hardware: true,
      audio: "system",
      warning: "Microphone access is blocked by Windows privacy settings — recording system audio only.",
      processCpuPercent: 12,
      workingSetBytes: 512 * 1024 * 1024,
      diskFreeBytes: 200 * 1_000_000_000,
    });
    const text = await renderAt("#/streaming");
    expect(text).toContain("Recording");
    expect(text).toContain("01:05");
    expect(text).toContain("1920×1080");
    expect(text).toContain("120 fps");
    expect(text).toContain("Microphone access is blocked");
  });

  it("keep-alive renders", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "KeepAlive", vmIp: "10.0.0.5", timeLeftMinutes: 900, keepAliveEnabled: true });
    const text = await renderAt("#/keepalive");
    expect(text.length).toBeGreaterThan(40);
  });

  it("keepalive after a closed stream offers a working Connect button", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "KeepAlive", vmIp: "10.0.0.5", timeLeftMinutes: 900, keepAliveEnabled: true });
    const before = bridge.invoked("session.connect").length;
    const text = await renderAt("#/keepalive");
    expect(text).toContain("Your PC is staying on");

    await act(async () => {
      const btn = [...document.querySelectorAll("button")].find((b) => b.textContent?.trim() === "Connect");
      btn?.click();
      await tick();
    });
    expect(bridge.invoked("session.connect").length).toBe(before + 1);
  });

  it("cooldown says how long it can take and keeps Start locked", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Cooldown" });
    const text = await renderAt("#/cooldown");
    expect(text).toContain("Your PC is shutting down");
    // The number is the longest it can take, and it says so.
    expect(text).toContain("seconds at most");
    const start = [...document.querySelectorAll("button")].find((b) => b.textContent?.trim() === "Start PC");
    expect(start?.disabled).toBe(true);
  });

  it("error screen renders from the host snapshot", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Error", error: "vmissue" });
    const text = await renderAt("#/errors/vmissue");
    expect(text).toContain(ERRORS.vmissue.title);
  });

  it("history renders empty with an honest empty state", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    const text = await renderAt("#/history");
    expect(text).toContain("No sessions yet");
  });

  it("logs renders empty until the host writes lines", async () => {
    pushSnap({ state: "Idle" });
    const text = await renderAt("#/logs");
    expect(text).toContain("Nothing logged yet.");
  });

  it("speedtest renders an honest not-measured state and survives navigation", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    const text = await renderAt("#/speedtest");
    expect(text).toContain("See what this connection can stream.");
    // No run yet — the one download gauge and four metrics must read "—" and
    // not invent numbers.
    expect(text).toContain("Download");
    expect(text).toContain("Ping");
    expect(text).toContain("Ping changes by");
    expect(text).toContain("Lost data");
    expect(text).toContain("Upload");
    expect(text).not.toMatch(/Download\d/);
    // The redesigned screen has one large download gauge and a four-item
    // metrics row, matching tests/cockpit.test.tsx.
    expect(document.querySelectorAll(".st-gauge").length).toBe(1);
    expect(document.querySelectorAll(".cockpit-instrument").length).toBe(0);
    expect(document.querySelector(".st-gauge")?.textContent).toContain("—");
    const metrics = [...document.querySelectorAll(".st-metric")];
    expect(metrics).toHaveLength(4);
    for (const metric of metrics) {
      expect(metric.querySelector(".st-metric-value")?.textContent).toContain("—");
    }
    // The screen must use the shell's real layout wrapper. A screen that
    // invents its own class names gets no positioning at all and piles
    // everything into the top-left corner.
    const body = document.querySelector(".page-body");
    expect(body, "screens must use the .page-body wrapper").toBeTruthy();
    expect(body!.querySelector(".page-head")).toBeTruthy();
  });

  /* A 355 Mbps down / 11 Mbps up line was recommended 720p60 at 5 Mbps,
     because the upload speed was multiplied by 0.8 and treated as the video
     ceiling. Video is a download number. This pins the real line's numbers. */
  it("a fast line with a thin uplink is recommended 1080p, not 720p", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });

    const result = {
      latencyMs: 56,
      latencyMinMs: 45,
      latencyMaxMs: 76,
      jitterMs: 9.7,
      lossPercent: 0,
      downloadMbps: 355,
      uploadMbps: 11,
      samples: [56, 52, 60],
      suggested: { bitrateKbps: 50000, resolution: "1080", fps: 120, thinUpload: false, downloadHeadroomKbps: 305000 },
      verdict: "excellent",
      completedAt: new Date().toISOString(),
    };
    bridge.responses.set("speedtest.status", result);

    const text = await renderAt("#/speedtest");
    expect(text).toContain("1080p");
    expect(text).toContain("120 fps");
    expect(text).not.toContain("720p");
    // Upload must be described as not limiting video.
    expect(text).toContain("Only download matters for the picture");
  });

  it("full maintenance notice can be dismissed and stops blocking the app", async () => {
    localStorage.removeItem("nova.maintenance.dismissed");
    bridge.emit("session.planChanged", idlePlan);
    bridge.emit("environment.changed", {
      maintenance: "full",
      maintenanceMessage: "Our service is under emergency maintenance.",
    });
    pushSnap({ state: "Idle" });

    let text = await renderAt("#/");
    expect(text).toContain("Antcloud is in maintenance");

    // Dismiss must remove the blocking scrim.
    await act(async () => {
      const btn = [...document.querySelectorAll("button")].find((b) => b.textContent?.trim() === "Close");
      expect(btn, "a Close button must exist").toBeTruthy();
      btn!.click();
      await tick();
    });

    text = document.body.textContent ?? "";
    expect(text).not.toContain("Antcloud is in maintenance");

    // Re-rendering the app must not bring it back: the dismissal is remembered.
    text = await renderAt("#/");
    expect(text).not.toContain("Antcloud is in maintenance");
  });

  /* Regression: the dismissal key used to include snapshot.updatedAt, which the
     host bumps on every snapshot — so closing the banner did nothing and it
     returned on the next refresh. It must survive snapshot churn. */
  it("a dismissed banner stays closed while snapshots keep arriving", async () => {
    localStorage.removeItem("nova.maintenance.dismissed");
    bridge.emit("session.planChanged", idlePlan);
    bridge.emit("environment.changed", {
      maintenance: "partial",
      maintenanceMessage: "Our service is live.",
      maintenanceStartTime: "2026-12-07T00:00:00Z",
    });
    pushSnap({ state: "Idle" });

    let text = await renderAt("#/");
    expect(text).toContain("Our service is live.");

    await act(async () => {
      const btn = [...document.querySelectorAll("button")].find((b) => b.getAttribute("aria-label") === "Dismiss");
      expect(btn, "the yellow banner needs a close control").toBeTruthy();
      btn!.click();
      await tick();
    });

    // Snapshots keep flowing — every state change carries a fresh updatedAt.
    for (const state of ["Starting", "Booting", "Ready", "Idle"]) {
      pushSnap({ state });
      await act(async () => {
        await tick(30);
      });
    }

    text = document.body.textContent ?? "";
    expect(text).not.toContain("Our service is live.");
    expect(text).not.toContain("Partly in maintenance");
  });

  it("partial maintenance minimises to a chip and re-expands", async () => {
    localStorage.removeItem("nova.maintenance.dismissed");
    bridge.emit("session.planChanged", idlePlan);
    bridge.emit("environment.changed", {
      maintenance: "partial",
      maintenanceMessage: "6 of 14 hosts are up in India.",
    });
    pushSnap({ state: "Idle" });

    let text = await renderAt("#/");
    expect(text).toContain("Partly in maintenance");

    await act(async () => {
      const btn = [...document.querySelectorAll("button")].find((b) => b.getAttribute("aria-label") === "Minimise");
      expect(btn, "a minimise control must exist").toBeTruthy();
      btn!.click();
      await tick();
    });

    text = document.body.textContent ?? "";
    expect(text).toContain("Partly in maintenance"); // still visible as a chip
    expect(text).not.toContain("6 of 14 hosts are up in India."); // body collapsed

    await act(async () => {
      const chip = document.querySelector(".banner-chip") as HTMLButtonElement | null;
      expect(chip, "the chip must be clickable").toBeTruthy();
      chip!.click();
      await tick();
    });

    text = document.body.textContent ?? "";
    expect(text).toContain("6 of 14 hosts are up in India.");
  });

  /* Regression: the dashboard's page links used to sit in the header's right
     column, under a banner pinned at y=96 — the banner covered the last 20px
     of that column, which was exactly the nav row. The links now live in a
     bottom bar. This asserts they are present AND in the footer, not the
     header, so a future banner cannot swallow them again. */
  it("dashboard page links render at the bottom and are reachable with a banner up", async () => {
    localStorage.removeItem("nova.maintenance.dismissed");
    bridge.emit("session.planChanged", idlePlan);
    bridge.emit("environment.changed", {
      maintenance: "partial",
      maintenanceMessage: "Our service is live. The stream may take some time to connect.",
    });
    pushSnap({ state: "Idle" });

    await renderAt("#/");

    const foot = document.querySelector(".fg-foot");
    expect(foot, "the dashboard needs a bottom bar for its page links").toBeTruthy();

    const links = [...foot!.querySelectorAll("a")].map((a) => a.textContent?.trim());
    expect(links).toEqual(["Logs", "Legal"]);

    // Main pages are in the menu at the top; the small links stay out of it.
    const header = document.querySelector(".scr-top");
    expect(header).toBeTruthy();
    expect(header!.querySelector(".fg-links"), "page links must not sit in the header").toBeNull();
  });

  it("settings renders with unknown client/version honest states", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    await renderAt("#/settings");
    await clickTab("Account");
    let text = document.body.textContent ?? "";
    expect(text).toContain("Supultimate");
    expect(text).not.toContain("ada@nova.example"); // no demo identity in host mode
    await clickTab("Help and logs");
    text = document.body.textContent ?? "";
    expect(text).not.toContain("Sample data");
    await clickTab("Updates");
    text = document.body.textContent ?? "";
    expect(text).toContain("Version unknown");
  });

  it("the menu is on every page, marks where you are and names the running session", async () => {
    bridge.emit("session.planChanged", idlePlan);
    bridge.emit("recording.changed", { state: "Idle" });
    pushSnap({ state: "Streaming", vmIp: "10.0.0.5", timeLeftMinutes: 1200 });
    await renderAt("#/streaming");
    await act(async () => {
      window.location.hash = "#/history";
      await tick(80);
    });
    const items = () =>
      [...document.querySelectorAll<HTMLAnchorElement>('nav[aria-label="Main menu"] a')].map((a) => a.textContent?.trim());
    const current = () => document.querySelector('nav[aria-label="Main menu"] [aria-current="page"]')?.textContent?.trim();
    expect(items()).toEqual(["Home", "Streaming", "History", "Speed test", "Settings"]);
    // The menu must not fade in again on every page change.
    expect(document.querySelector(".scr-top")?.className).not.toContain("nova-rise");
    expect(current()).toBe("History");

    // The time left counts down with the session, not with the last plan update.
    expect(document.querySelector(".scr-foot-plan")?.textContent).toMatch(/^20h.* left$/);
    // A running recording stays in sight from every page.
    await act(async () => bridge.emit("recording.changed", { state: "Recording", elapsedMs: 65_000 }));
    expect(items()[1]).toMatch(/^Streaming.*01:05$/);
    await act(async () => bridge.emit("recording.changed", { state: "Idle" }));

    await act(async () => {
      window.location.hash = "#/stream-settings";
      await tick(80);
    });
    expect(current()).toBe("Settings");

    pushSnap({ state: "Idle" });
    await act(async () => {
      await tick(80);
    });
    expect(items()).toEqual(["Home", "History", "Speed test", "Settings"]);
  });

  it("the old data page opens history", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    await renderAt("#/data");
    expect(window.location.hash).toBe("#/history");
  });

  it("dev states screen renders (previews only)", async () => {
    bridge.emit("session.planChanged", idlePlan);
    pushSnap({ state: "Idle" });
    const text = await renderAt("#/dev/states");
    expect(text.length).toBeGreaterThan(40);
  });
});
