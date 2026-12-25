"use client";

/**
 * The Antcloud mark. The selected neon "A" is the single brand asset used by
 * the login instrument, screen chrome and the Windows icon. `draw` gives it a
 * one-shot entrance; `live` adds the same slow breath the old gauge mark had.
 */
export function NovaMark({
  size = 28,
  live = true,
  draw = false,
  className,
}: {
  /** Rendered width/height in px. */
  size?: number;
  /** Slow glow breath. */
  live?: boolean;
  /** Fade/scale in on mount. */
  draw?: boolean;
  /** Kept for call-site compatibility; the raster mark carries its own colour. */
  tone?: "mint" | "ink" | "amber";
  className?: string;
}) {
  return (
    <span
      className={`nova-mark${live ? " nova-mark-live" : ""}${draw ? " nova-mark-draw" : ""}${className ? ` ${className}` : ""}`}
      style={{ width: size, height: size }}
      aria-hidden="true"
    >
      <img
        className="nova-mark-img"
        src="/icons/antcloud-mark.png"
        alt=""
        width={size}
        height={size}
        draggable={false}
      />
    </span>
  );
}
