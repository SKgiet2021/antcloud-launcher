"use client";

import { useSyncExternalStore } from "react";

/**
 * Connectivity — a tiny store around the browser's own online/offline events.
 * A dev override (?offline=1) forces the state so the banner, the toasts and
 * the guards can be demoed without pulling the network cable.
 */

interface ConnState {
  online: boolean;
  override: boolean | null;
}

let state: ConnState = { online: true, override: null };
const listeners = new Set<() => void>();

function emit() {
  state = { ...state };
  listeners.forEach((l) => l());
}

let bound = false;

/** Bind the browser events once; returns a no-op unsubscribe. */
export function bindConnectivity(): () => void {
  if (typeof window === "undefined") return () => undefined;
  if (!bound) {
    bound = true;
    state = { ...state, online: navigator.onLine };
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOffline);
    // Whoever listened before this still has the first guess, "online".
    if (!state.online) emit();
  }
  return () => undefined;
}

function onOnline() {
  state = { ...state, online: true };
  emit();
}

function onOffline() {
  state = { ...state, online: false };
  emit();
}

/** Dev/demo override — true forces offline, false forces online, null defers to the browser. */
export function setConnectivityOverride(forcedOffline: boolean | null) {
  if (state.override === forcedOffline) return;
  state = { ...state, override: forcedOffline };
  emit();
}

function snapshot(): boolean {
  return state.override === null ? state.online : !state.override;
}

export function useConnectivity(): boolean {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb);
      return () => {
        listeners.delete(cb);
      };
    },
    snapshot,
    () => true,
  );
}
