"use client";

import { createElement, useRef, type HTMLAttributes, type ReactNode } from "react";
import { useRefraction, type GlassShape } from "@zakisheriff/liquid-glass";
import { cn } from "@/lib/utils";

type GlassProps = Omit<HTMLAttributes<HTMLElement>, "children"> & {
  as?: "div" | "section" | "aside" | "form";
  /** Optical recipe — the engine bakes one displacement map per shape+size. */
  shape?: GlassShape;
  children?: ReactNode;
} & Record<`data-${string}`, unknown>;

/**
 * <Glass> — a Antcloud surface wearing the Liquid Glass material.
 *
 * Renders a plain element with the library's `.lg-glass` class and wires the
 * refraction engine to it: on Chromium (the launcher's WebView2 target) the
 * backdrop is bent through a ray-traced displacement map — the aurora behind
 * the sign-in panel genuinely refracts at the rim. Browsers without backdrop
 * SVG filters fall back to blur + baked specular rim, and
 * `prefers-reduced-transparency` resolves everything to solid surfaces.
 *
 * Press physics (swell/lean) stay out on purpose: how controls answer a press
 * lives in styles/motion.css, for all of them alike.
 */
export function Glass({ as = "div", shape, className, children, ...rest }: GlassProps) {
  const ref = useRef<HTMLElement | null>(null);
  useRefraction(ref, {
    kind: "surface",
    bezel: 16,
    thickness: 24,
    ior: 1.36,
    dispersion: 0.22,
    ...shape,
  });
  return createElement(
    as as "div",
    { ref, className: cn("lg-glass", className), ...rest },
    children,
  );
}
