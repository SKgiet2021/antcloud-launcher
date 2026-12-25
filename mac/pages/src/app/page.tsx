"use client";

import dynamic from "next/dynamic";

/**
 * The whole Antcloud launcher is a client-side app (hash routing inside a single
 * Next route), rendered as a fixed 1440×900 artboard scaled to the window.
 * It is loaded browser-only: the mock controller owns timers and clocks.
 */
const NovaApp = dynamic(() => import("@/components/nova/NovaApp"), {
  ssr: false,
  loading: () => (
    <div
      aria-busy="true"
      aria-label="Antcloud is starting"
      style={{
        position: "fixed",
        inset: 0,
        display: "grid",
        placeItems: "center",
        background: "var(--board)",
        color: "var(--ink-4)",
        fontFamily: "var(--ff-mono)",
        fontSize: 12,
        letterSpacing: "0.14em",
      }}
    >
      ANTCLOUD
    </div>
  ),
});

export default function Page() {
  return <NovaApp />;
}
