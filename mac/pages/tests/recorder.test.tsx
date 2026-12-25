import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import type { RecordingStatus } from "@/lib/nova/types";
import { FakeBridge } from "./fakeBridge";

const mocks = vi.hoisted(() => ({
  recording: { value: null as unknown },
  nova: {
    startRecording: vi.fn(async () => {}),
    stopRecording: vi.fn(async () => {}),
    pauseRecording: vi.fn(async () => {}),
    resumeRecording: vi.fn(async () => {}),
    takeScreenshot: vi.fn(async () => "C:\\shot.png"),
  },
  ok: vi.fn(),
  error: vi.fn(),
}));

vi.mock("@/lib/nova/useNova", async (load) => {
  const real = await load<typeof import("@/lib/nova/useNova")>();
  return {
    ...real,
    nova: mocks.nova,
    toast: { ...real.toast, ok: mocks.ok, error: mocks.error },
    useNova: () => ({ ...real.useNova(), recording: mocks.recording.value }),
  };
});

const { Recorder, fmtBytes, fmtRoom } = await import("@/components/nova/Recorder");
const { MotionLayer } = await import("@/components/nova/MotionLayer");
const { dismissToast, pushToast, useToasts } = await import("@/lib/nova/useNova");

const status = (over: Partial<RecordingStatus> = {}): RecordingStatus => ({
  state: "Idle", filePath: null, elapsedMs: 0, width: 1920, height: 1080, fps: 60, bitrateKbps: 20_000, hardware: true,
  audio: "system", warning: null, error: null, processCpuPercent: 4, workingSetBytes: 0, diskFreeBytes: 54e9, fileBytes: 0,
  ...over,
});

let root: Root | null = null;
let container: HTMLDivElement;

const show = (node: React.ReactNode) => {
  root ??= createRoot(container);
  act(() => root!.render(<MemoryRouter>{node}</MemoryRouter>));
};
const button = (label: string) =>
  [...container.querySelectorAll("button")].find((b) => b.textContent?.trim() === label) as HTMLButtonElement | undefined;
const click = async (label: string) => act(async () => button(label)!.click());
const press = async (key: string) =>
  act(async () => {
    window.dispatchEvent(new KeyboardEvent("keydown", { key, ctrlKey: true, shiftKey: true }));
  });

beforeEach(() => {
  vi.clearAllMocks();
  mocks.recording.value = status();
  container = document.createElement("div");
  document.body.appendChild(container);
});
afterEach(() => {
  act(() => root?.unmount());
  root = null;
  container.remove();
  delete (window as unknown as { nova?: unknown }).nova;
});

describe("recorder", () => {
  it("offers recording and screenshots as two different buttons", async () => {
    show(<Recorder />);
    expect(button("Start recording")!.className).not.toBe(button("Screenshot")!.className);
    expect(container.querySelector(".rec-clock")).toBeNull();
    expect(button("Pause")).toBeUndefined();

    await click("Start recording");
    expect(mocks.nova.startRecording).toHaveBeenCalledOnce();
  });

  it("shows the running time and its numbers while it records", async () => {
    mocks.recording.value = status({ state: "Recording", elapsedMs: 84_500, fileBytes: 212e6 });
    show(<Recorder />);
    expect(container.querySelector(".rec-clock")!.textContent).toContain("01:24");
    const text = container.querySelector(".rec-stats")!.textContent!;
    for (const part of ["212 MB", "1920×1080, 60 fps", "20 Mbps, GPU", "Stream", "about 6 h", "4% CPU"]) expect(text).toContain(part);

    await click("Pause");
    await click("Stop recording");
    expect(mocks.nova.pauseRecording).toHaveBeenCalledOnce();
    expect(mocks.nova.stopRecording).toHaveBeenCalledOnce();
  });

  it("goes on after a pause", async () => {
    mocks.recording.value = status({ state: "Paused", elapsedMs: 5000 });
    show(<Recorder />);
    await click("Resume");
    expect(mocks.nova.resumeRecording).toHaveBeenCalledOnce();
  });

  it("can't be started again while the video is being saved", async () => {
    mocks.recording.value = status({ state: "Finalizing", elapsedMs: 5000 });
    show(<Recorder />);
    expect(button("Saving")!.disabled).toBe(true);
    await press("R");
    expect(mocks.nova.startRecording).not.toHaveBeenCalled();
  });

  it("names the finished video and opens its folder", async () => {
    const bridge = new FakeBridge();
    const invoke = vi.spyOn(bridge, "invoke").mockResolvedValue(null as never);
    (window as unknown as { nova?: unknown }).nova = bridge;
    mocks.recording.value = status({ filePath: "C:\\Videos\\Antcloud\\one.mp4", elapsedMs: 84_000, fileBytes: 1.24e9 });
    show(<Recorder />);
    expect(container.querySelector(".rec-saved")!.textContent).toContain("one.mp4");
    expect(container.querySelector(".rec-saved")!.textContent).toContain("1.2 GB");
    await click("Show in folder");
    expect(invoke).toHaveBeenCalledWith("recording.showInFolder");
  });

  it("says why a recording failed and lets you try again", () => {
    mocks.recording.value = status({ state: "Error", error: "The disk is full." });
    show(<Recorder />);
    expect(container.textContent).toContain("The disk is full.");
    expect(button("Start recording")!.disabled).toBe(false);
  });

  it("says in words what did not work, never a code", async () => {
    show(<Recorder />);
    mocks.nova.startRecording.mockRejectedValueOnce(new Error("notStreaming"));
    await click("Start recording");
    expect(mocks.error).toHaveBeenLastCalledWith("Recording not started", "There is no stream at the moment.");
    mocks.nova.takeScreenshot.mockRejectedValueOnce(new Error("somethingNew"));
    await click("Screenshot");
    expect(mocks.error).toHaveBeenLastCalledWith("Screenshot not saved", "Try again.");
  });

  it("answers a screenshot on the button itself", async () => {
    show(<Recorder />);
    await click("Screenshot");
    expect(button("Saved")).toBeDefined();
    expect(container.querySelector(".rec-flash")).not.toBeNull();
    expect(mocks.ok).toHaveBeenCalledWith("Screenshot saved", "C:\\shot.png");
  });

  it("listens to its shortcuts", async () => {
    show(<Recorder />);
    await press("R");
    await press("S");
    await press("P"); // nothing to pause
    expect(mocks.nova.startRecording).toHaveBeenCalledOnce();
    expect(mocks.nova.takeScreenshot).toHaveBeenCalledOnce();
    expect(mocks.nova.pauseRecording).not.toHaveBeenCalled();
  });

  it("does not stop again while the start shortcut is held down", async () => {
    mocks.recording.value = status({ state: "Recording" });
    show(<Recorder />);
    for (const key of ["r", "p", "s"])
      await act(async () => {
        window.dispatchEvent(new KeyboardEvent("keydown", { key, ctrlKey: true, shiftKey: true, repeat: true }));
      });
    expect(mocks.nova.stopRecording).not.toHaveBeenCalled();
    expect(mocks.nova.pauseRecording).not.toHaveBeenCalled();
    expect(mocks.nova.takeScreenshot).not.toHaveBeenCalled();
  });

  it("writes sizes and time left in plain words", () => {
    expect([fmtBytes(0), fmtBytes(400_000), fmtBytes(340e6), fmtBytes(1.24e9)]).toEqual(["0 MB", "under 1 MB", "340 MB", "1.2 GB"]);
    expect([fmtRoom(0, 20_000), fmtRoom(1e6, 20_000), fmtRoom(4.5e9, 20_000), fmtRoom(54e9, 20_000)]).toEqual([
      "—", "under a minute", "30 min", "about 6 h",
    ]);
  });
});

describe("motion", () => {
  const animate = vi.fn();
  beforeEach(() => {
    animate.mockClear();
    Object.assign(Element.prototype, { animate });
    vi.spyOn(HTMLElement.prototype, "offsetWidth", "get").mockReturnValue(50);
    vi.spyOn(Element.prototype, "getBoundingClientRect").mockImplementation(function (this: Element) {
      return new DOMRect(this.id === "b" ? 50 : 0, 0, 50, 20);
    });
  });
  afterEach(() => {
    vi.restoreAllMocks();
    delete (Element.prototype as { animate?: unknown }).animate;
    document.getElementById("nova-reduce-motion")?.remove();
  });

  const pick = async () => {
    const seg = (on: string) => (
      <>
        <MotionLayer />
        <div className="seg">
          <button id="a" role="radio" aria-checked={on === "a"} />
          <button id="b" role="radio" aria-checked={on === "b"} />
        </div>
        <button className="btn">Go</button>
      </>
    );
    show(seg("a"));
    show(seg("b"));
    await act(async () => {}); // the watcher reports after the change
    container.querySelector(".btn")!.dispatchEvent(new MouseEvent("pointerdown", { bubbles: true, clientX: 5, clientY: 5 }));
  };

  it("glides the highlight to the new choice and rings where you press", async () => {
    await pick();
    expect(animate.mock.calls.map((c) => c[1].pseudoElement)).toEqual(["::before", "::after"]);
    expect(animate.mock.calls[0][0][0].transform).toBe("translate(-50px, 0px)");
  });

  it("stays still when less motion is asked for", async () => {
    const style = document.createElement("style");
    style.id = "nova-reduce-motion";
    document.head.appendChild(style);
    await pick();
    expect(animate).not.toHaveBeenCalled();
  });

  it("lets a pop-up slide out before it is gone", async () => {
    vi.useFakeTimers();
    try {
      const Toasts = () => <p>{useToasts().map((t) => `${t.title}${t.leaving ? " leaving" : ""}`).join()}</p>;
      show(<Toasts />);
      let id = 0;
      act(() => void (id = pushToast({ kind: "info", title: "Hi" })));
      act(() => dismissToast(id));
      expect(container.textContent).toBe("Hi leaving");
      act(() => void vi.advanceTimersByTime(200));
      expect(container.textContent).toBe("");
    } finally {
      vi.useRealTimers();
    }
  });
});
