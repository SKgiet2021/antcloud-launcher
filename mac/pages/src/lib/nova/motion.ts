/** Movement that CSS alone can't do: it needs to know where something was. */

/** True when the person or their Windows asked for less motion. */
export function calm(): boolean {
  return (
    typeof window === "undefined" ||
    document.getElementById("nova-reduce-motion") !== null ||
    (window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false)
  );
}

const token = (name: string, fallback: string) =>
  getComputedStyle(document.documentElement).getPropertyValue(name).trim() || fallback;

/** Plays on a pseudo-element; browsers and tests without support just skip it. */
function play(el: Element, pseudoElement: string, frames: Keyframe[], duration: number, easing: string) {
  try {
    el.animate?.(frames, { pseudoElement, duration, easing });
  } catch {
    // Decoration only.
  }
}

/** Slides the highlight (`::before`) of a newly picked item over from the old one. */
export function glide(to: HTMLElement, from: DOMRect) {
  if (calm()) return;
  const now = to.getBoundingClientRect();
  // The whole app is drawn scaled to the window, so screen pixels are not CSS pixels.
  const scale = now.width / to.offsetWidth;
  if (!(scale > 0) || (now.left === from.left && now.top === from.top)) return;
  play(
    to,
    "::before",
    [
      {
        transform: `translate(${(from.left - now.left) / scale}px, ${(from.top - now.top) / scale}px)`,
        width: `${from.width / scale}px`,
        height: `${from.height / scale}px`,
      },
      { transform: "none", width: `${to.offsetWidth}px`, height: `${to.offsetHeight}px` },
    ],
    340,
    // No spring: past the last item it would make the list scroll.
    token("--ease-out", "ease-out"),
  );
}

/** A soft ring from the spot that was pressed (`::after`). */
export function ripple(el: HTMLElement, x: number, y: number) {
  if (calm()) return;
  const box = el.getBoundingClientRect();
  if (!box.width || !box.height) return;
  const at = `${(((x - box.left) / box.width) * 100).toFixed(1)}% ${(((y - box.top) / box.height) * 100).toFixed(1)}%`;
  play(
    el,
    "::after",
    [
      { opacity: 0.22, clipPath: `circle(0% at ${at})` },
      { opacity: 0, clipPath: `circle(150% at ${at})` },
    ],
    520,
    token("--ease-out", "ease-out"),
  );
}
