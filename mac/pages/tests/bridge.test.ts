import { describe, expect, it } from "vitest";
import { HostSessionController } from "@/bridge/hostSessionController";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import { MockSessionController } from "@/lib/nova/mockController";

/* ————————————————————————————————————————————————————————————————————————————
   Bridge method/event mapping: MockSessionController → MockHostBridge →
   HostSessionController. Everything the UI sees must arrive through the
   bridge event surface, never by reaching into the mock's internals.
   ———————————————————————————————————————————————————————————————————————————— */

function makeStack() {
  const mock = new MockSessionController();
  const bridge = new MockHostBridge(mock);
  const controller = new HostSessionController(bridge, { demo: true });
  return { mock, bridge, controller };
}

describe("bridge method/event mapping", () => {
  it("session.login flows through the bridge and returns a plan", async () => {
    const { controller } = makeStack();
    const plan = await controller.login("ada@nova.example", "1234");
    expect(plan.planName.length).toBeGreaterThan(0);
    expect(controller.plan).not.toBeNull();
    expect(controller.state.plan).not.toBeNull();
    expect(controller.state.snapshot.state).toBe("Idle");
    controller.dispose();
  });

  it("snapshot + plan events fire on the bridge when the mock state changes", async () => {
    const { bridge, controller } = makeStack();
    const snaps: unknown[] = [];
    const plans: unknown[] = [];
    const offSnap = bridge.on("session.snapshotChanged", (p) => snaps.push((p as { state: string }).state));
    const offPlan = bridge.on("session.planChanged", (p) => plans.push((p as { planName: string } | null)?.planName ?? null));
    await controller.login("ada@nova.example", "1234");
    expect(snaps).toContain("Idle");
    expect(plans.some((p) => typeof p === "string")).toBe(true);
    offSnap();
    offPlan();
    controller.dispose();
  });

  it("settings.set is optimistic, reaches the mock, and reconciles via settings.changed", async () => {
    const { mock, controller } = makeStack();
    await controller.login("ada@nova.example", "1234");
    controller.setSettings({ fps: 120 });
    expect(controller.state.settings.fps).toBe(120);
    expect(mock.state.settings.fps).toBe(120);
    controller.dispose();
  });

  it("applyPreset applies the preset both sides", async () => {
    const { mock, controller } = makeStack();
    await controller.login("ada@nova.example", "1234");
    controller.applyPreset("Competitive");
    expect(controller.state.settings.preset).toBe("Competitive");
    expect(controller.state.settings.fps).toBe(240);
    expect(mock.state.settings.preset).toBe("Competitive");
    controller.dispose();
  });

  it("keepAlive.toggle reaches the mock and flips snapshot.keepAliveEnabled", async () => {
    const { mock, controller } = makeStack();
    await controller.login("ada@nova.example", "1234");
    controller.toggleKeepAlive();
    expect(mock.state.snapshot.keepAliveEnabled).toBe(true);
    controller.dispose();
  });

  it("contract start() goes through session.start", async () => {
    const { mock, controller } = makeStack();
    await controller.login("ada@nova.example", "1234");
    await controller.start({ settings: controller.state.settings, keepAlive: false });
    expect(mock.state.snapshot.state).toBe("Starting");
    expect(controller.state.snapshot.state).toBe("Starting");
    controller.dispose();
  });

  it("mock errors map into the host controller's Error state", async () => {
    const { mock, controller } = makeStack();
    await controller.login("ada@nova.example", "1234");
    mock.injectError("serversfull");
    expect(controller.state.snapshot.state).toBe("Error");
    expect(controller.state.snapshot.error).toBe("serversfull");
    controller.dispose();
  });

  it("update.check drives the mock updater and progresses", async () => {
    const { mock, controller } = makeStack();
    await controller.login("ada@nova.example", "1234");
    mock.setFlag({ updateAvailable: true });
    controller.runUpdate();
    // the mock advances its fake download on its 250 ms clock
    await new Promise((r) => setTimeout(r, 600));
    expect(controller.state.client.updateProgress).not.toBeNull();
    controller.dispose();
  });
});
