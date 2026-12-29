import type { VegaState } from "@/bridge/types";
import type { VegaHelper } from "@/components/nova/vegaBrain";
import { onVegaState, vegaGet } from "./vega";

/* The helper's on/ready state, shared by her panel and the Mac's floating bar.
   `vega.get` is the only source; before the first answer the helper is off. */

let helper: VegaHelper = { on: false, ready: false };
const listeners = new Set<() => void>();

function same(a: VegaHelper, b: VegaHelper): boolean {
  return a.on === b.on && a.ready === b.ready;
}

function adopt(state: VegaState): void {
  const next = helperOf(state);
  if (same(next, helper)) return;
  helper = next;
  listeners.forEach((listener) => listener());
}

/** Reads the two bits from a `vega.get` answer; anything else means off. */
export function helperOf(state: unknown): VegaHelper {
  const value = state as { settings?: { enabled?: unknown }; ready?: unknown } | null | undefined;
  const on = value?.settings?.enabled === true;
  return { on, ready: on && value?.ready === true };
}

// Every settings call in the page also keeps the bar's helper state current.
onVegaState(adopt);

export function currentHelper(): VegaHelper {
  return helper;
}

/** Asks the app once for the helper's state. Never throws or blocks the caller. */
export async function refreshHelper(): Promise<VegaHelper> {
  try {
    adopt(await vegaGet());
  } catch {
    // Keep what was last known; a browser without the app still answers with off.
  }
  return helper;
}

export function subscribeHelper(listener: () => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}
