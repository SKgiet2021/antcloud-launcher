"use client";

import { createContext, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { Sky } from "./Sky";
import { askMacApp, inMacApp } from "@/lib/nova/platform";

export const FRAME_W = 1440;
export const FRAME_H = 900;

/** The Mac title bar is as tall as a native window's toolbar. */
const MAC_BAR_H = 52;
/** The page's own header moves into the title bar, so its space is cut off. */
const MAC_CROP = 72;

/** Where the header goes in the Mac app. Null puts it inside the frame. */
export const TitleBarSlot = createContext<HTMLElement | null>(null);

const onControl = (event: MouseEvent) => (event.target as HTMLElement).closest("a, button, input, .vega-panel") !== null;

/**
 * A fixed 1440 × 900 artboard scaled to fit the window — the same frame the
 * selected design uses, so every screen is pixel-faithful at 1440×900 and
 * stays fully visible at 1280×800 and below.
 *
 * In the Mac app the header sits in the window's title bar at its real size,
 * next to the close, minimize and zoom buttons, and the artboard fills the rest.
 */
export function Frame({ children, label }: { children: ReactNode; label: string }) {
  const host = useRef<HTMLDivElement>(null);
  const [scale, setScale] = useState(1);
  const [mac] = useState(inMacApp);
  const [slot, setSlot] = useState<HTMLElement | null>(null);
  const height = mac ? FRAME_H - MAC_CROP : FRAME_H;

  useLayoutEffect(() => {
    const el = host.current;
    if (!el) return;
    const measure = () => {
      const w = el.clientWidth;
      const h = el.clientHeight - (mac ? MAC_BAR_H : 0);
      setScale(Math.min(w / FRAME_W, h / height));
    };
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    window.addEventListener("resize", measure);
    return () => {
      ro.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [mac, height]);

  // The header comes into the title bar through a portal, and React hands its
  // events to the page it came from. The bar only hears them from the browser.
  useEffect(() => {
    if (!slot) return;
    const down = (event: MouseEvent) => {
      if (event.button === 0 && event.detail === 1 && !onControl(event)) askMacApp("app.dragWindow");
    };
    const doubleClick = (event: MouseEvent) => {
      if (!onControl(event)) askMacApp("app.titleBarDoubleClick");
    };
    slot.addEventListener("mousedown", down);
    slot.addEventListener("dblclick", doubleClick);
    return () => {
      slot.removeEventListener("mousedown", down);
      slot.removeEventListener("dblclick", doubleClick);
    };
  }, [slot]);

  const artboard = (
    <div
      className="frame-outer"
      style={{ width: FRAME_W * scale, height: height * scale, overflow: mac ? "hidden" : undefined }}
    >
      <div
        className="frame-inner"
        style={{ transform: mac ? `scale(${scale}) translateY(${-MAC_CROP}px)` : `scale(${scale})` }}
      >
        {children}
      </div>
    </div>
  );

  return (
    <TitleBarSlot.Provider value={slot}>
      <div ref={host} className="nova-viewport" data-mac={mac || undefined} role="region" aria-label={label}>
        <Sky />
        {mac && <div ref={setSlot} className="mac-titlebar" />}
        {artboard}
      </div>
    </TitleBarSlot.Provider>
  );
}
