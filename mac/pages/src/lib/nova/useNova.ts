"use client";

import { useEffect, useRef, useSyncExternalStore } from "react";
import { createSessionController, type NovaController } from "./bridge";
import type { NovaState, NovaEvent } from "./mockController";

/** The singleton controller — mock behind a WebView2-ready bridge. */
export const nova: NovaController = createSessionController();

/** Reactive read of the whole runtime state. */
export function useNova(): NovaState {
  return useSyncExternalStore(
    (cb) => nova.subscribe(cb),
    () => nova.state,
    () => nova.state,
  );
}

/** Subscribe to runtime events (warnings, plan-over, …). */
export function useNovaEvents(cb: (e: NovaEvent) => void) {
  const ref = useRef(cb);
  ref.current = cb;
  useEffect(() => nova.on((e) => ref.current(e)), []);
}

/* ————————————————————————————— toasts ——————————————————————————————— */

export type ToastKind = "info" | "ok" | "warn" | "error";

export interface Toast {
  id: number;
  kind: ToastKind;
  title: string;
  body?: string;
  action?: { label: string; run: () => void };
  /** Sliding out, about to be removed. */
  leaving?: boolean;
}

let toastId = 1;

const listeners = new Set<() => void>();
let toasts: Toast[] = [];

function emitToasts() {
  toasts = [...toasts];
  listeners.forEach((l) => l());
}

export function pushToast(t: Omit<Toast, "id">, ttl = 4600) {
  const id = toastId++;
  toasts = [...toasts, { ...t, id }];
  listeners.forEach((l) => l());
  setTimeout(() => dismissToast(id), ttl);
  return id;
}

export function dismissToast(id: number) {
  if (!toasts.some((t) => t.id === id && !t.leaving)) return;
  // It slides out first; the list closes up once it is gone.
  toasts = toasts.map((t) => (t.id === id ? { ...t, leaving: true } : t));
  listeners.forEach((l) => l());
  setTimeout(() => {
    toasts = toasts.filter((t) => t.id !== id);
    listeners.forEach((l) => l());
  }, 180);
}

export function useToasts(): Toast[] {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb);
      return () => listeners.delete(cb);
    },
    () => toasts,
    () => toasts,
  );
}

export const toast = {
  info: (title: string, body?: string) => pushToast({ kind: "info", title, body }),
  ok: (title: string, body?: string) => pushToast({ kind: "ok", title, body }),
  warn: (title: string, body?: string) => pushToast({ kind: "warn", title, body }, 6500),
  error: (title: string, body?: string) => pushToast({ kind: "error", title, body }, 7500),
};
