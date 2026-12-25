import { describe, expect, it, vi } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { MockSessionController } from "@/lib/nova/mockController";
import {
  BridgeMethods,
  type SpeedTestResult,
  type UpdateCheckResult,
} from "@/bridge/types";
import { FakeBridge } from "./fakeBridge";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

class SpeedBridge extends FakeBridge {
  runs: Array<ReturnType<typeof deferred<SpeedTestResult>>> = [];

  override invoke<T = unknown>(method: string, payload?: unknown): Promise<T> {
    if (method === BridgeMethods.speedTestRun) {
      this.invokes.push({ method, payload });
      const run = deferred<SpeedTestResult>();
      this.runs.push(run);
      return run.promise as Promise<T>;
    }
    return super.invoke<T>(method, payload);
  }
}

const goodResult: SpeedTestResult = {
  latencyMs: 42,
  jitterMs: 2,
  lossPercent: 0,
  downloadMbps: 55,
  uploadMbps: 14,
  verdict: "good",
};

describe("preset outcomes", () => {
  it("host applyPreset resolves true and adopts valid host settings", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.settingsApplyPreset, {
      preset: "Competitive",
      resolution: "P720",
      fps: 240,
    });
    const controller = new HostSessionController(bridge);

    await expect(controller.applyPreset("Competitive")).resolves.toBe(true);
    expect(controller.state.settings.preset).toBe("Competitive");
    expect(controller.state.settings.fps).toBe(240);
    controller.dispose();
  });

  it("host applyPreset resolves false without inventing settings", async () => {
    const bridge = new FakeBridge();
    const controller = new HostSessionController(bridge);
    const before = { ...controller.state.settings };

    await expect(controller.applyPreset("Competitive")).resolves.toBe(false);
    expect(controller.state.settings).toEqual(before);

    bridge.failures.set(BridgeMethods.settingsApplyPreset, new Error("host unavailable"));
    await expect(controller.applyPreset("Competitive")).resolves.toBe(false);
    expect(controller.state.settings).toEqual(before);
    controller.dispose();
  });

  it("mock applyPreset resolves true only for supported presets", async () => {
    const mock = new MockSessionController();

    await expect(mock.applyPreset("Competitive")).resolves.toBe(true);
    expect(mock.state.settings.preset).toBe("Competitive");
    expect(mock.state.settings.fps).toBe(240);

    const before = { ...mock.state.settings };
    await expect(mock.applyPreset("Unknown" as never)).resolves.toBe(false);
    expect(mock.state.settings).toEqual(before);
    mock.dispose();
  });
});

describe("speed test cancellation", () => {
  it("returns the prior valid result on cancellation instead of unreachable", async () => {
    const bridge = new SpeedBridge();
    const controller = new HostSessionController(bridge);

    const first = controller.runSpeedTest();
    bridge.runs[0].resolve(goodResult);
    await expect(first).resolves.toEqual(goodResult);

    const second = controller.runSpeedTest();
    controller.cancelSpeedTest();
    expect(bridge.invoked(BridgeMethods.speedTestCancel)).toHaveLength(1);
    bridge.runs[1].reject(new Error("Speed test canceled"));

    await expect(second).resolves.toEqual(goodResult);
    await expect(controller.lastSpeedTest()).resolves.toEqual(goodResult);
    controller.dispose();
  });

  it("ignores a late result after cancellation and reflects host status", async () => {
    const bridge = new SpeedBridge();
    const prior: SpeedTestResult = { ...goodResult, latencyMs: 39 };
    const late: SpeedTestResult = { ...goodResult, latencyMs: 85, verdict: "unstable" };
    bridge.responses.set(BridgeMethods.speedTestStatus, prior);
    const controller = new HostSessionController(bridge);

    const run = controller.runSpeedTest();
    controller.cancelSpeedTest();

    await expect(run).resolves.toEqual(prior);
    bridge.runs[0].resolve(late);
    await new Promise((resolve) => setTimeout(resolve, 0));
    await expect(controller.lastSpeedTest()).resolves.toEqual(prior);
    controller.dispose();
  });

  it("still reports a genuine non-cancelled failure", async () => {
    const bridge = new SpeedBridge();
    bridge.responses.set(BridgeMethods.speedTestStatus, goodResult);
    const controller = new HostSessionController(bridge);

    const run = controller.runSpeedTest();
    bridge.runs[0].reject(new Error("No route to host"));

    await expect(run).resolves.toEqual({ verdict: "unreachable", error: "No route to host" });
    await expect(controller.lastSpeedTest()).resolves.toEqual(goodResult);
    controller.dispose();
  });
});

describe("update truthfulness", () => {
  it("runUpdate adopts real progress without fabricating 0% or downloading", async () => {
    const bridge = new FakeBridge();
    bridge.responses.set(BridgeMethods.updateCheck, {
      available: true,
      latestVersion: "2.0.0",
    } satisfies UpdateCheckResult);
    const controller = new HostSessionController(bridge);
    await new Promise((resolve) => setTimeout(resolve, 0));

    controller.runUpdate();
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(controller.state.client.latestVersion).toBe("2.0.0");
    expect(controller.state.client.updating).toBe(false);
    expect(controller.state.client.updateProgress).toBeNull();
    expect(bridge.invoked(BridgeMethods.updateDownload)).toHaveLength(0);
    expect(bridge.invoked(BridgeMethods.shellOpenUpdate)).toHaveLength(0);
    controller.dispose();
  });

  it("mock runUpdate simulates demo progress without subscribers", () => {
    vi.useFakeTimers();
    const mock = new MockSessionController();
    try {
      mock.setFlag({ updateAvailable: true });
      mock.runUpdate();
      expect(mock.state.client.updating).toBe(true);
      expect(mock.state.client.updateProgress).toBe(0);

      vi.advanceTimersByTime(500);
      expect(mock.state.client.updating).toBe(true);
      expect(mock.state.client.updateProgress).toBe(12);
      expect(mock.state.client.version).toBe("1.4.2");

      vi.advanceTimersByTime(3750);
      expect(mock.state.client.updating).toBe(false);
      expect(mock.state.client.updateProgress).toBeNull();
      expect(mock.state.client.version).toBe("1.5.0");
    } finally {
      mock.dispose();
      vi.useRealTimers();
    }
  });
});