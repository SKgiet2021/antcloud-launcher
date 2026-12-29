import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { moodOf, Sky } from "../src/components/nova/Sky";
import { nova } from "../src/lib/nova/useNova";

let root: Root;
let host: HTMLElement;
const show = () => act(() => root.render(<Sky />));

describe("the sky", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    host = document.body.appendChild(document.createElement("div"));
    root = createRoot(host);
    vi.spyOn(document, "hasFocus").mockReturnValue(true);
  });
  afterEach(() => {
    act(() => root.unmount());
    host.remove();
    vi.restoreAllMocks();
    vi.useRealTimers();
  });

  it("follows the PC", () => {
    expect(moodOf("Idle")).toBe("off");
    expect(moodOf("Booting")).toBe("flying");
    expect(moodOf("Streaming")).toBe("on");
    expect(moodOf("KeepAlive")).toBe("on");
    expect(moodOf("Error")).toBe("trouble");
  });

  it("is decoration only", () => {
    show();
    expect(host.querySelector(".sky")?.getAttribute("aria-hidden")).toBe("true");
  });

  it("stands still while a stream runs and while nobody looks", () => {
    show();
    act(() => nova.setState("Idle"));
    expect(vi.getTimerCount()).toBeGreaterThan(0);
    const beating = vi.getTimerCount();
    act(() => nova.setState("Streaming"));
    expect(vi.getTimerCount()).toBeLessThan(beating);
    act(() => nova.setState("Idle"));
    vi.spyOn(document, "hasFocus").mockReturnValue(false);
    const before = vi.getTimerCount();
    act(() => void window.dispatchEvent(new Event("blur")));
    expect(vi.getTimerCount()).toBe(before - 1);
  });
});
