"use client";

import type { ReactNode } from "react";
import type { VegaModel } from "@/bridge/types";
import { vegaModelBadge, vegaModelBadgeTitle } from "@/lib/nova/vegaModel";

/* ————————————————————————————————————————————————————————————————————————————
   The small line symbols beside a model's name. Each one says what a model
   can take in or give out, with a word for the main use in front. Every icon
   carries its own title and aria-label, and the words never rely on colour.
   ———————————————————————————————————————————————————————————————————————————— */

export type VegaSymbolName =
  | "all"
  | "multi"
  | "text"
  | "image"
  | "hears"
  | "video"
  | "file"
  | "speaks"
  | "live"
  | "makesPictures";

const SYMBOL_LABELS: Record<VegaSymbolName, string> = {
  all: "All models",
  multi: "Multi-purpose",
  text: "Text",
  image: "Sees pictures",
  hears: "Hears sound",
  video: "Watches video",
  file: "Reads files",
  speaks: "Speaks",
  live: "Live conversation",
  makesPictures: "Makes pictures",
};

const SYMBOL_PATHS: Record<VegaSymbolName, ReactNode> = {
  all: (
    <>
      <rect x="4" y="4" width="6" height="6" rx="1" />
      <rect x="14" y="4" width="6" height="6" rx="1" />
      <rect x="4" y="14" width="6" height="6" rx="1" />
      <rect x="14" y="14" width="6" height="6" rx="1" />
    </>
  ),
  multi: (
    <>
      <path d="m12 3 1.8 4.2L18 9l-4.2 1.8L12 15l-1.8-4.2L6 9l4.2-1.8Z" />
      <path d="m19 15 .9 2.1L22 18l-2.1.9L19 21l-.9-2.1L16 18l2.1-.9Z" />
      <path d="m5 14 .9 2.1L8 17l-2.1.9L5 20l-.9-2.1L2 17l2.1-.9Z" />
    </>
  ),
  text: <path d="M4 6h16M4 12h12M4 18h8" />,
  image: (
    <>
      <path d="M2.5 12s3.5-6 9.5-6 9.5 6 9.5 6-3.5 6-9.5 6-9.5-6-9.5-6Z" />
      <circle cx="12" cy="12" r="2.5" />
    </>
  ),
  hears: <path d="M4 10v4M8 7v10M12 4v16M16 8v8M20 10v4" />,
  video: (
    <>
      <rect x="2" y="6" width="14" height="12" rx="2" />
      <path d="m16 10.5 5.2-3.1a.5.5 0 0 1 .8.4v8.4a.5.5 0 0 1-.8.4L16 13.5" />
    </>
  ),
  file: (
    <>
      <path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8Z" />
      <path d="M14 3v5h5" />
      <path d="M9 13h6M9 17h4" />
    </>
  ),
  speaks: (
    <>
      <path d="M11 5 6 9H3v6h3l5 4z" />
      <path d="M15.5 8.5a5 5 0 0 1 0 7" />
      <path d="M18.5 5.5a9 9 0 0 1 0 13" />
    </>
  ),
  live: (
    <>
      <circle cx="12" cy="12" r="2" />
      <path d="M7.5 7.5a6.4 6.4 0 0 0 0 9M16.5 7.5a6.4 6.4 0 0 1 0 9" />
      <path d="M4.5 4.5a10.6 10.6 0 0 0 0 15M19.5 4.5a10.6 10.6 0 0 1 0 15" />
    </>
  ),
  makesPictures: (
    <>
      <rect x="3" y="4" width="18" height="16" rx="2" />
      <circle cx="8.5" cy="9.5" r="1.5" />
      <path d="m21 15-5-4-8 7" />
    </>
  ),
};

export function SymbolIcon({ name, size = 15 }: { name: VegaSymbolName; size?: number }) {
  const label = SYMBOL_LABELS[name];
  return (
    <svg
      className="vega-icon"
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={1.8}
      strokeLinecap="round"
      strokeLinejoin="round"
      role="img"
      aria-label={label}
      focusable="false"
    >
      <title>{label}</title>
      {SYMBOL_PATHS[name]}
    </svg>
  );
}

/** The symbols a known model gets from what it takes in and gives out. */
export function vegaModelSymbols(model: VegaModel): VegaSymbolName[] {
  if (!model.known) return [];
  const list: VegaSymbolName[] = [];
  if (model.kind === "live") list.push("live");
  if (model.takes.includes("text") || model.gives.includes("text")) list.push("text");
  if (model.takes.includes("image")) list.push("image");
  if (model.takes.includes("audio")) list.push("hears");
  if (model.takes.includes("video")) list.push("video");
  if (model.takes.includes("file")) list.push("file");
  if (model.gives.includes("audio")) list.push("speaks");
  if (model.gives.includes("image")) list.push("makesPictures");
  return list;
}

/** A model's type word in front, then one small icon for each thing it does. */
export function ModelSymbols({ model, className }: { model: VegaModel; className?: string }) {
  const badge = vegaModelBadge(model);
  const badgeTitle = vegaModelBadgeTitle(model);
  const symbols = vegaModelSymbols(model);
  return (
    <span className={className ? `vega-symbols ${className}` : "vega-symbols"}>
      <span
        className="vega-badge"
        data-kind={model.kind}
        data-known={model.known ? "yes" : "no"}
        title={badgeTitle}
        aria-label={badgeTitle ? `${badge}. ${badgeTitle}` : badge}
      >
        {badge}
      </span>
      {symbols.length > 0 && (
        <span className="vega-symbol-icons">
          {symbols.map((name) => (
            <SymbolIcon key={name} name={name} />
          ))}
        </span>
      )}
    </span>
  );
}
