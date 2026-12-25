"use client";

import { nova, useNova } from "@/lib/nova/useNova";
import type { StreamSettings } from "@/lib/nova/types";

const OPTIONS: ReadonlyArray<{ value: StreamSettings["leaveAction"]; label: string }> = [
  { value: "Ask", label: "Ask" },
  { value: "Keep", label: "Keep on" },
  { value: "Stop", label: "Stop" },
];

/** Saved choice for Ctrl+F9: ask, keep the PC on, or stop it. */
export function LeaveChoice() {
  const n = useNova();
  return (
    <div className="seg" role="radiogroup" aria-label="When I leave the stream">
      {OPTIONS.map((option) => {
        const selected = (n.settings.leaveAction ?? "Ask") === option.value;
        return (
          <button
            key={option.value}
            type="button"
            role="radio"
            aria-checked={selected}
            className={selected ? "seg-opt seg-on" : "seg-opt"}
            onClick={() => void nova.setSettings({ leaveAction: option.value })}
          >
            {option.label}
          </button>
        );
      })}
    </div>
  );
}
