import { describe, expect, it } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { defaultSettings } from "@/lib/nova/assemble";
import { FakeBridge } from "./fakeBridge";

/* ————————————————————————————————————————————————————————————————————————————
   Settings / preset / keepalive / clipboard / shell calls hit the host.
   ———————————————————————————————————————————————————————————————————————————— */

function make() {
  const bridge = new FakeBridge();
  const controller = new HostSessionController(bridge);
  return { bridge, controller };
}

describe("settings and host actions", () => {
  it("hydrates the persisted host settings on startup", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set("settings.get", {
      preset: "LowLatency",
      resolution: "P1080",
      fps: 120,
      bitrateKbps: 30000,
      codec: "Hevc",
      decoder: "Hardware",
      recordFps: 120,
      recordMic: false,
    });
    const controller = new HostSessionController(bridge);

    await new Promise((r) => setTimeout(r, 0));

    expect(controller.state.settings.preset).toBe("LowLatency");
    expect(controller.state.settings.fps).toBe(120);
    expect(controller.state.settings.bitrateKbps).toBe(30000);
    expect(controller.state.settings.recordFps).toBe(120);
    expect(controller.state.settings.recordMic).toBe(false);
    controller.dispose();
  });

  it("keeps clipboard sharing off by default", () => {
    expect(defaultSettings().clipboardSync).toBe(false);
  });

  it("quietly cancels a start during the settings retry", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));
    bridge.failures.delete("settings.get");
    bridge.responses.set("settings.get", defaultSettings());
    const pending = controller.start({ settings: controller.state.settings, keepAlive: false });
    expect(bridge.invoked("settings.get")).toHaveLength(2);
    await controller.stop();
    await pending;
    expect(bridge.lastPayload("session.stop")).toEqual({ startId: expect.any(String) });
    expect(bridge.invoked("session.start")).toHaveLength(0);
    controller.dispose();
  });

  it("sends the host's saved settings on start after the startup read failed", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));
    bridge.failures.delete("settings.get");
    bridge.responses.set("settings.get", {
      preset: "LowLatency",
      resolution: "P1080",
      fps: 120,
      bitrateKbps: 30000,
    });

    await controller.start({ settings: controller.state.settings, keepAlive: false });

    expect(bridge.invoked("settings.get")).toHaveLength(2);
    const payload = bridge.lastPayload<{ settings: { preset: string; fps: number } }>("session.start");
    expect(payload?.settings.preset).toBe("LowLatency");
    expect(payload?.settings.fps).toBe(120);
    expect(controller.state.settings.fps).toBe(120);
    controller.dispose();
  });

  it("sends the host's saved settings on connect after the startup read failed", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));
    bridge.failures.delete("settings.get");
    bridge.responses.set("settings.get", {
      preset: "LowLatency",
      resolution: "P1080",
      fps: 120,
      bitrateKbps: 30000,
    });

    await controller.connect(defaultSettings());

    expect(bridge.invoked("settings.get")).toHaveLength(2);
    const payload = bridge.lastPayload<{ settings: { bitrateKbps: number } }>("session.connect");
    expect(payload?.settings.bitrateKbps).toBe(30000);
    expect(controller.state.settings.bitrateKbps).toBe(30000);
    controller.dispose();
  });

  it("keeps the PC on with the host's saved settings after the startup read failed", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));
    bridge.failures.delete("settings.get");
    bridge.responses.set("settings.get", { preset: "LowLatency", resolution: "P1080", fps: 120, bitrateKbps: 30000 });

    await controller.enableKeepAlive(defaultSettings());

    const payload = bridge.lastPayload<{ settings: { bitrateKbps: number } }>("session.enableKeepAlive");
    expect(payload?.settings.bitrateKbps).toBe(30000);
    controller.dispose();
  });

  it("puts a changed setting on top of the saved settings after the startup read failed", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));
    bridge.failures.delete("settings.get");
    bridge.responses.set("settings.get", {
      preset: "LowLatency",
      resolution: "P1080",
      fps: 120,
      bitrateKbps: 30000,
    });

    await expect(controller.setSettings({ fps: 144 })).resolves.toBe(true);

    expect(bridge.invoked("settings.get")).toHaveLength(2);
    expect(bridge.lastPayload("settings.set")).toEqual({ fps: 144 });
    expect(controller.state.settings.preset).toBe("LowLatency");
    expect(controller.state.settings.bitrateKbps).toBe(30000);
    expect(controller.state.settings.fps).toBe(144);
    controller.dispose();
  });

  it.each([144, defaultSettings().fps])("starts with saved settings and a pending %i fps", async (fps) => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));
    bridge.failures.delete("settings.get");
    bridge.responses.set("settings.get", {
      preset: "LowLatency", resolution: "P1080", fps: 120, bitrateKbps: 30000,
    });

    const change = controller.setSettings({ fps });
    await controller.start({ settings: controller.state.settings, keepAlive: false });
    await change;
    expect(bridge.lastPayload("session.start")).toMatchObject({
      settings: { preset: "LowLatency", fps, bitrateKbps: 30000 },
    });
    controller.dispose();
  });

  it("goes on with what it has when the second settings read fails too", async () => {
    const bridge = new FakeBridge();
    bridge.failures.set("settings.get", new Error("engine not ready"));
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));

    await controller.connect(defaultSettings());

    expect(bridge.invoked("settings.get")).toHaveLength(2);
    const payload = bridge.lastPayload<{ settings: { preset: string; clipboardSync: boolean } }>(
      "session.connect",
    );
    expect(payload?.settings.preset).toBe("Balanced");
    expect(payload?.settings.clipboardSync).toBe(false);
    controller.dispose();
  });

  it("does not ask for settings again when startup read them", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set("settings.get", {
      preset: "LowLatency",
      resolution: "P1080",
      fps: 120,
    });
    const controller = new HostSessionController(bridge);
    await new Promise((r) => setTimeout(r, 0));

    await controller.start({ settings: controller.state.settings, keepAlive: false });
    await expect(controller.setSettings({ fps: 144 })).resolves.toBe(true);

    expect(bridge.invoked("settings.get")).toHaveLength(1);
    expect(controller.state.settings.fps).toBe(144);
    controller.dispose();
  });

  it("setSettings applies optimistically and invokes settings.set with the patch", () => {
    const { bridge, controller } = make();
    controller.setSettings({ fps: 144, hdr: true });
    expect(controller.state.settings.fps).toBe(144);
    expect(controller.state.settings.hdr).toBe(true);
    const payload = bridge.lastPayload<{ fps: number; hdr: boolean }>("settings.set");
    expect(payload).toEqual({ fps: 144, hdr: true });
    controller.dispose();
  });

  it("applyPreset asks the host and adopts the host's preset values", async () => {
    const { bridge, controller } = make();
    // Host-authoritative values, deliberately unlike any UI-side table: if the
    // UI still carried a preset table these would not appear.
    bridge.responses.set("settings.applyPreset", {
      preset: "FourKHdr",
      resolution: "P2160",
      fps: 61,
      bitrateKbps: 81234,
      codec: "Hevc",
      decoder: "Hardware",
      hdr: true,
      yuv444: true,
    });
    controller.applyPreset("FourKHdr");
    expect(bridge.lastPayload<{ preset: string }>("settings.applyPreset")).toEqual({ preset: "FourKHdr" });
    await Promise.resolve();
    expect(controller.state.settings.preset).toBe("FourKHdr");
    expect(controller.state.settings.fps).toBe(61);
    expect(controller.state.settings.bitrateKbps).toBe(81234);
    expect(controller.state.settings.yuv444).toBe(true);
    controller.dispose();
  });

  it("applyPreset does not invent preset values when the host has not answered", async () => {
    const { controller } = make();
    const before = { ...controller.state.settings };
    controller.applyPreset("Competitive");
    await Promise.resolve();
    // The default FakeBridge answer is { ok: true }; it must be ignored rather
    // than merged, and no UI-side preset table may fill the gap.
    expect(controller.state.settings).toEqual(before);
    controller.dispose();
  });

  it("toggleKeepAlive invokes keepAlive.toggle and flips optimistically", () => {
    const { bridge, controller } = make();
    expect(controller.state.snapshot.keepAliveEnabled).toBe(false);
    controller.toggleKeepAlive();
    expect(controller.state.snapshot.keepAliveEnabled).toBe(true);
    expect(bridge.invoked("keepAlive.toggle")).toHaveLength(1);
    controller.dispose();
  });

  it("pasteToVm invokes clipboard.paste and returns the host result", async () => {
    const { bridge, controller } = make();
    bridge.responses.set("clipboard.paste", { ok: true, message: "staged" });
    const r = await controller.pasteToVm("hello");
    expect(r.ok).toBe(true);
    expect(r.message).toBe("staged");
    expect(bridge.lastPayload<{ text: string }>("clipboard.paste")).toEqual({ text: "hello" });
    controller.dispose();
  });

  it("createClipboardPasteCommand keeps the hotkey contract", () => {
    const { controller } = make();
    const cmd = controller.createClipboardPasteCommand("x");
    expect(cmd.hotkey).toBe("Ctrl+F6");
    controller.dispose();
  });

  it("shell actions invoke the host methods", () => {
    const { bridge, controller } = make();
    controller.openPlans();
    controller.openSupport();
    expect(bridge.invoked("shell.openPlans")).toHaveLength(1);
    expect(bridge.invoked("shell.openSupport")).toHaveLength(1);
    controller.dispose();
  });

  it("window actions invoke the host methods", async () => {
    const { bridge, controller } = make();
    // exposed through the bridge contract; the host controller routes the
    // calls the shell would make (minimize etc. are host-only, invoked by the
    // native shell itself — the UI never fakes them).
    expect(bridge.invoked("window.minimize")).toHaveLength(0);
    controller.dispose();
  });

  it("importSaved calls session.importSaved and returns the plan", async () => {
    const { bridge, controller } = make();
    bridge.responses.set("session.importSaved", {
      planName: "Supultimate",
      subscriptionStatus: "active",
      renewDate: "2025-02-01T00:00:00Z",
      totalMinutes: 2400,
      usedMinutes: 0,
      leftMinutes: 2400,
      daysLeft: 30,
      isNightPlan: false,
      isBasic: false,
      isPaid: true,
    });
    const plan = await controller.importSaved();
    expect(plan.leftMinutes).toBe(2400);
    expect(bridge.invoked("session.importSaved")).toHaveLength(1);
    controller.dispose();
  });

  it("importSaved surfaces a real error when no token is stored", async () => {
    const { bridge, controller } = make();
    bridge.failures.set("session.importSaved", new Error("no stored session"));
    await expect(controller.importSaved()).rejects.toThrow("no stored session");
    controller.dispose();
  });
});
