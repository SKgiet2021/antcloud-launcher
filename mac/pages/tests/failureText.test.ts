import { describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { BridgeEvents, BridgeMethods } from "@/bridge/types";
import { failureText } from "@/lib/nova/failureText";
import { toast } from "@/lib/nova/useNova";
import { FakeBridge } from "./fakeBridge";

describe("failureText", () => {
  it("never shows a code", () => {
    expect(failureText(new Error("unknown"))).toBe("Try again.");
    expect(failureText(new Error("somethingNew"), "Nothing changed.")).toBe("Nothing changed.");
    expect(failureText(new Error("notNow"))).toBe("Your cloud PC can't be started right now.");
    expect(failureText(new Error("offline"))).toMatch(/Wi-Fi/);
    expect(failureText(undefined)).toBe("Try again.");
  });

  it("keeps a sentence", () => {
    expect(failureText(new Error("The disk is full."))).toBe("The disk is full.");
  });
});

describe("a slider that moves quickly", () => {
  it("saves one value at a time, the last one last, and never jumps back", async () => {
    const bridge = new FakeBridge();
    const sent: number[] = [];
    let answer: (value: unknown) => void = () => {};
    const invoke = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method !== BridgeMethods.settingsSet) return invoke(method, payload);
      sent.push((payload as { bitrateKbps: number }).bitrateKbps);
      return new Promise<unknown>((resolve) => (answer = resolve));
    }) as typeof bridge.invoke;
    const controller = new HostSessionController(bridge);

    const results = [20000, 20500, 21000, 21500].map((bitrateKbps) => controller.setSettings({ bitrateKbps }));
    expect(sent).toEqual([20000]);

    bridge.emit(BridgeEvents.settingsChanged, { bitrateKbps: 20000 });
    expect(controller.state.settings.bitrateKbps).toBe(21500);

    answer({ ok: true });
    await results[0];
    await Promise.resolve();
    expect(sent).toEqual([20000, 21500]);
    answer({ ok: true });

    expect(await Promise.all(results)).toEqual([true, true, true, true]);
    expect(controller.state.settings.bitrateKbps).toBe(21500);
    controller.dispose();
  });
});

describe("a preset and single changes", () => {
  it("reach the host one after the other, so none of them undoes a newer one", async () => {
    const bridge = new FakeBridge();
    const sent: string[] = [];
    const answers: Array<(value: unknown) => void> = [];
    const invoke = bridge.invoke.bind(bridge);
    bridge.invoke = ((method: string, payload?: unknown) => {
      if (method !== BridgeMethods.settingsSet && method !== BridgeMethods.settingsApplyPreset) return invoke(method, payload);
      sent.push(JSON.stringify(payload));
      return new Promise<unknown>((resolve) => answers.push(resolve));
    }) as typeof bridge.invoke;
    const controller = new HostSessionController(bridge);
    const answer = async (value: unknown) => {
      answers.shift()!(value);
      await new Promise((resolve) => setTimeout(resolve, 0));
    };

    const first = controller.setSettings({ fps: 90 });
    const preset = controller.applyPreset("Competitive");
    const last = controller.setSettings({ fps: 144 });
    expect(sent).toEqual(['{"fps":90}']);
    await answer({ ok: true });
    expect(sent).toEqual(['{"fps":90}', '{"preset":"Competitive"}']);
    // What the preset sets is newer than the first change, but older than the last one.
    await answer({ ...controller.state.settings, preset: "Competitive", fps: 120, bitrateKbps: 40000 });
    expect(controller.state.settings.bitrateKbps).toBe(40000);
    expect(controller.state.settings.fps).toBe(144);
    await answer({ ok: true });
    expect(sent.at(-1)).toBe('{"fps":144}');
    expect(await Promise.all([first, preset, last])).toEqual([true, true, true]);
    controller.dispose();
  });
});

describe("a call that failed", () => {
  const failing = (method: string, code: string) => {
    const bridge = new FakeBridge();
    bridge.failures.set(method, new Error(code));
    return { bridge, controller: new HostSessionController(bridge) };
  };

  it.each([
    ["paste", BridgeMethods.clipboardPaste, (c: HostSessionController) => c.pasteToVm("x").then((r) => r.message)],
    ["report", BridgeMethods.diagnosticsExport, (c: HostSessionController) => c.exportDiagnostics().then((r) => r.error)],
    ["update check", BridgeMethods.updateCheck, (c: HostSessionController) => c.checkUpdate().then((r) => r?.error)],
    ["update", BridgeMethods.updateDownload, (c: HostSessionController) => c.downloadUpdate().then((r) => r.error)],
  ])("answers with a sentence, not with a code (%s)", async (_what, method, call) => {
    const { controller } = failing(method, "somethingNew");
    expect(await call(controller)).toBe("Try again.");
    controller.dispose();
  });

  it.each(["serverProblem", "vmissue", "somethingNew"])(
    "says that the PC is still on when connecting failed (%s)",
    async (code) => {
      const { bridge, controller } = failing(BridgeMethods.sessionConnect, code);
      const snapshot = { state: "Ready", vmIp: "10.0.0.5", updatedAt: new Date().toISOString() };
      bridge.responses.set(BridgeMethods.sessionCurrent, { snapshot });
      const error = vi.spyOn(toast, "error").mockReturnValue(0);
      await controller.connect(controller.state.settings);
      expect(error).toHaveBeenCalledTimes(1);
      const [title, body] = error.mock.calls[0];
      expect(title).toBe("The stream didn't open");
      expect(body).toMatch(/still on/);
      expect(body).not.toMatch(/start/i);
      error.mockRestore();
      controller.dispose();
    },
  );
});
