"use client";

import { useEffect, useRef } from "react";
import { calm } from "@/lib/nova/motion";
import type { SessionState } from "@/lib/nova/types";
import { useNova } from "@/lib/nova/useNova";

/** How the PC is doing, as the weather of the sky. */
export type Mood = "off" | "flying" | "on" | "trouble";

export function moodOf(state: SessionState): Mood {
  switch (state) {
    case "Starting":
    case "Booting":
    case "Ready":
    case "Connecting":
      return "flying";
    case "Streaming":
    case "KeepAlive":
      return "on";
    case "Error":
      return "trouble";
    default:
      return "off";
  }
}

/** One block of the planet, in points. The widget draws the same planet with smaller ones. */
const BLOCK = 4;
const RADIUS = 34;
/** Where the planet's middle stands, from the left and the bottom edge. Pages with
 *  words in this corner go without it (glass.css). */
const PLANET = { left: 84, bottom: 26 };
/** Milliseconds between two pictures of the stars. */
const TWINKLE = 1600;
const FLY = 80;

const LOOK: Record<Mood, { cloud: string; low: string; planet: [string, string, string, string]; ring: string }> = {
  off: { cloud: "--sky-violet", low: "--sky-teal", planet: ["--planet-1", "--planet-2", "--planet-3", "--planet-4"], ring: "--sky-ring" },
  flying: { cloud: "--sky-violet", low: "--sky-teal", planet: ["--planet-1", "--planet-2", "--planet-3", "--planet-4"], ring: "--sky-ring" },
  on: { cloud: "--sky-teal", low: "--sky-violet", planet: ["--planet-1", "--planet-2", "--planet-3", "--planet-4"], ring: "--sky-ring" },
  trouble: { cloud: "--sky-coral", low: "--sky-violet", planet: ["--planet-hot-1", "--planet-hot-2", "--planet-hot-3", "--planet-hot-4"], ring: "--sky-ring" },
};

function fit(canvas: HTMLCanvasElement, width: number, height: number): CanvasRenderingContext2D | null {
  const sharp = window.devicePixelRatio || 1;
  canvas.width = Math.round(width * sharp);
  canvas.height = Math.round(height * sharp);
  const context = canvas.getContext("2d");
  context?.setTransform(sharp, 0, 0, sharp, 0, 0);
  return context;
}

function paintSpace(canvas: HTMLCanvasElement, width: number, height: number, mood: Mood) {
  const context = fit(canvas, width, height);
  if (!context) return;
  const style = getComputedStyle(canvas);
  const color = (name: string) => style.getPropertyValue(name).trim();
  const look = LOOK[mood];

  const night = context.createLinearGradient(0, 0, width * 0.3, height);
  night.addColorStop(0, color("--sky-night"));
  night.addColorStop(0.55, color("--sky-blue"));
  night.addColorStop(1, color("--sky-deep"));
  context.fillStyle = night;
  context.fillRect(0, 0, width, height);

  const cloud = (x: number, y: number, radius: number, name: string, strength: number) => {
    const glow = context.createRadialGradient(x, y, 0, x, y, radius);
    glow.addColorStop(0, color(name));
    // Its own colour without strength: plain "transparent" is black, and greys the edge.
    glow.addColorStop(1, `${color(name)}00`);
    context.globalAlpha = strength;
    context.fillStyle = glow;
    context.fillRect(0, 0, width, height);
    context.globalAlpha = 1;
  };
  cloud(width * 0.96, height * 0.02, height * 0.95, look.cloud, 0.34);
  cloud(width * 0.1, height * 1.02, height * 0.85, look.low, 0.22);
}

/** The planet of the widget: its shadow made of dots, half below the edge. Here
 *  the light comes from the bright cloud, up on the right. */
function paintPlanet(canvas: HTMLCanvasElement, width: number, height: number, mood: Mood) {
  const context = fit(canvas, width, height);
  if (!context) return;
  const style = getComputedStyle(canvas);
  const color = (name: string) => style.getPropertyValue(name).trim();
  const look = LOOK[mood];
  const centerX = PLANET.left;
  const centerY = height - PLANET.bottom;
  for (let y = -RADIUS; y <= RADIUS; y++) {
    for (let x = -RADIUS * 2; x <= RADIUS * 2; x++) {
      const far = Math.hypot(x, y) / RADIUS;
      const tilt = y - x * 0.28;
      const ring = Math.hypot(x / (RADIUS * 1.85), tilt / (RADIUS * 0.42));
      const onRing = ring < 1 && ring > 0.8 && (tilt >= 0 || far > 1);
      if (!onRing && far > 1) continue;
      if (onRing) context.fillStyle = color(look.ring);
      else {
        const light = Math.hypot(x - RADIUS * 0.42, y + RADIUS * 0.5) / RADIUS + 0.05 * Math.sin((y + x * 0.28) * 0.7);
        const tone = light * 2.1 - 0.1 + ((x + y) % 2 === 0 ? 0.32 : 0);
        context.fillStyle = color(look.planet[Math.min(3, Math.max(0, Math.floor(tone)))]);
      }
      context.fillRect(centerX + x * BLOCK, centerY + y * BLOCK, BLOCK, BLOCK);
    }
  }
}

function paintStars(canvas: HTMLCanvasElement, context: CanvasRenderingContext2D, width: number, height: number, tick: number, flying: boolean) {
  context.clearRect(0, 0, width, height);
  context.fillStyle = getComputedStyle(canvas).getPropertyValue("--sky-star").trim();
  const count = Math.round((width * height) / 7000);
  for (let index = 0; index < count; index++) {
    const near = index % 7 === 0;
    const speed = flying ? (near ? 14 : 5 + (index % 3) * 2) : 0;
    const left = (index * index * 37 + index * 211) % width;
    const x = (((left - tick * speed) % width) + width) % width;
    const y = (index * index * 53 + index * 97) % height;
    const long = flying && index % 4 === 0 ? 16 + (index % 3) * 14 : near ? 3 : 2;
    context.globalAlpha = flying ? 0.5 : [0.18, 0.34, 0.7][(index + tick) % 3];
    context.fillRect(Math.round(x), Math.round(y), long, near ? 3 : 2);
  }
  context.globalAlpha = 1;
}

/** The sky behind every page. It stands still while a stream runs, while nobody looks
 *  at the window, and for people who asked for less motion. */
export function Sky() {
  const { snapshot } = useNova();
  const mood = moodOf(snapshot.state);
  const streaming = snapshot.state === "Streaming";
  const space = useRef<HTMLCanvasElement>(null);
  const old = useRef<HTMLCanvasElement>(null);
  const stars = useRef<HTMLCanvasElement>(null);
  const planet = useRef<HTMLCanvasElement>(null);
  const shown = useRef<Mood | null>(null);

  useEffect(() => {
    const host = space.current?.parentElement;
    if (!host || !space.current || !old.current || !stars.current || !planet.current) return;
    const [back, before, front, ball] = [space.current, old.current, stars.current, planet.current];
    const flying = mood === "flying";
    let context: CanvasRenderingContext2D | null = null;
    let width = 0;
    let height = 0;
    let tick = 0;

    // The new weather comes up under the picture of the old one.
    if (shown.current && shown.current !== mood && !calm() && back.width > 0) {
      before.width = back.width;
      before.height = back.height;
      before.getContext("2d")?.drawImage(back, 0, 0);
      before.animate?.([{ opacity: 1 }, { opacity: 0 }], { duration: 900, easing: "ease-out" });
    }
    shown.current = mood;

    const paint = () => {
      width = host.clientWidth;
      height = host.clientHeight;
      if (width === 0 || height === 0) return;
      paintSpace(back, width, height, mood);
      paintPlanet(ball, width, height, mood);
      context = fit(front, width, height);
      if (context) paintStars(front, context, width, height, tick, flying);
    };
    paint();
    const watcher = new ResizeObserver(() => {
      if (host.clientWidth !== width || host.clientHeight !== height) paint();
    });
    watcher.observe(host);

    let timer: ReturnType<typeof setInterval> | undefined;
    const run = () => {
      clearInterval(timer);
      timer = undefined;
      if (streaming || document.hidden || !document.hasFocus() || calm()) return;
      timer = setInterval(() => {
        tick += 1;
        if (context) paintStars(front, context, width, height, tick, flying);
      }, flying ? FLY : TWINKLE);
    };
    run();
    window.addEventListener("focus", run);
    window.addEventListener("blur", run);
    document.addEventListener("visibilitychange", run);
    return () => {
      clearInterval(timer);
      watcher.disconnect();
      window.removeEventListener("focus", run);
      window.removeEventListener("blur", run);
      document.removeEventListener("visibilitychange", run);
    };
  }, [mood, streaming]);

  return (
    <div className="sky" data-mood={mood} aria-hidden="true">
      <canvas ref={space} />
      <canvas ref={old} style={{ opacity: 0 }} />
      <canvas ref={stars} className="sky-stars" />
      <canvas ref={planet} className="sky-planet" />
    </div>
  );
}
