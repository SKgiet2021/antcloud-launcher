"use client";

import { useEffect, useState } from "react";
import "../../styles/screens/mascot.css";

export type VegaMood = "idle" | "happy" | "working" | "shy" | "alert" | "cheer";

const MOODS: VegaMood[] = ["idle", "happy", "working", "shy", "alert", "cheer"];

/** Vega herself. All six drawings are loaded at once, so a change of mood never waits. */
export function VegaFigure({ mood = "idle", className }: { mood?: VegaMood; className?: string }) {
  // The hop plays when her mood changes, not when the page opens.
  const [hops, setHops] = useState(0);
  const [last, setLast] = useState(mood);
  useEffect(() => {
    if (mood === last) return;
    setLast(mood);
    setHops((n) => n + 1);
  }, [mood, last]);
  return (
    <span className={`vega${className ? ` ${className}` : ""}`} data-mood={mood} aria-hidden="true">
      <span className="vega-body" key={hops} data-hop={hops > 0 || undefined}>
        {MOODS.map((m) => (
          <img key={m} src={`/vega/cut/vega-${m}.png`} alt="" width={512} height={512} data-on={m === mood || undefined} draggable={false} />
        ))}
      </span>
    </span>
  );
}
