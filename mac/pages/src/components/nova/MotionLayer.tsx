"use client";

import { useEffect } from "react";
import { calm, glide, ripple } from "@/lib/nova/motion";
import { shortcut, usePlatform } from "@/lib/nova/platform";

const PRESSABLE = ".btn, .rec-btn, .game-tile, .au-submit";
/** Groups where one item is picked and carries the highlight. */
const GROUPS = ".seg, .page-tabs, .set-rail";
const PICKED = ["aria-checked", "aria-selected", "data-on"];

const isPicked = (el: Element) =>
  el.hasAttribute("data-on") || PICKED.some((name) => el.getAttribute(name) === "true");

/** Answers presses, picks and shortcuts for the whole app from one place. Nothing here
 *  runs by itself, so it costs nothing while a stream is open. */
export function MotionLayer() {
  const mac = usePlatform();
  useEffect(() => {
    const onPress = (e: PointerEvent) => {
      const el = (e.target as Element | null)?.closest?.<HTMLElement>(PRESSABLE);
      if (el && !el.matches(":disabled, [aria-disabled='true']")) ripple(el, e.clientX, e.clientY);
    };

    const watcher = new MutationObserver((changes) => {
      const groups = new Map<Element, { from?: HTMLElement; to?: HTMLElement }>();
      for (const { target } of changes) {
        const group = (target as Element).parentElement?.closest(GROUPS);
        if (!group) continue;
        const pair = groups.get(group) ?? {};
        pair[isPicked(target as Element) ? "to" : "from"] = target as HTMLElement;
        groups.set(group, pair);
      }
      for (const { from, to } of groups.values()) {
        if (from && to) glide(to, from.getBoundingClientRect());
      }
    });
    watcher.observe(document.body, { subtree: true, attributes: true, attributeFilter: PICKED });

    // A shortcut on screen dips when its real keys are pressed.
    const onKey = (e: KeyboardEvent) => {
      if (e.repeat || calm()) return;
      // With Option held a Mac types a sign instead of the letter.
      const letter = e.altKey ? /^Key([A-Z])$/.exec(e.code)?.[1] : undefined;
      const name = letter ?? (e.key.length === 1 ? e.key.toUpperCase() : e.key);
      const combo = [
        e.ctrlKey && "Ctrl",
        mac && e.metaKey && "Meta",
        e.altKey && "Alt",
        e.shiftKey && "Shift",
        name,
      ]
        .filter(Boolean)
        .join("+");
      const label = shortcut(combo, mac);
      for (const cap of document.querySelectorAll<HTMLElement>(".keycap")) {
        if (cap.textContent !== label) continue;
        cap.animate?.(
          [{ translate: "0 0" }, { translate: "0 2px", borderColor: "var(--mint)", color: "var(--mint)", offset: 0.25 }, { translate: "0 0" }],
          { duration: 420, easing: "ease-out" },
        );
      }
    };

    document.addEventListener("pointerdown", onPress);
    document.addEventListener("keydown", onKey, true);
    return () => {
      watcher.disconnect();
      document.removeEventListener("pointerdown", onPress);
      document.removeEventListener("keydown", onKey, true);
    };
  }, [mac]);
  return null;
}
