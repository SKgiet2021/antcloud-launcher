import type { UpdateCheckResult } from "@/bridge/types";

export const LOCAL_CUSTOM_REVISION = "R3";
export const LOCAL_BASELINE_VERSION = "0.17.6";
export const UPDATE_DISMISS_KEY = "nova.update.dismissed";
export const UPDATE_CHECK_FAILED_LABEL = "Couldn't check for updates";

export type UpdateCheckOutcome = "available" | "current" | "failed";

/** A missing result or an error means unknown, never "up to date". */
export function updateCheckOutcome(result: UpdateCheckResult | null | undefined): UpdateCheckOutcome {
  if (!result || (typeof result.error === "string" && result.error.trim().length > 0)) {
    return "failed";
  }
  return result.available ? "available" : "current";
}

export function updateCheckLabel(outcome: UpdateCheckOutcome): string {
  if (outcome === "failed") return UPDATE_CHECK_FAILED_LABEL;
  if (outcome === "available") return "Update available";
  return "No update available";
}

/** Normalise a vendor-reported version; "Unknown" and blanks are not versions. */
export function knownVersion(version: string | null | undefined): string | null {
  const trimmed = version?.trim();
  return trimmed && trimmed !== "Unknown" ? trimmed : null;
}

export function updateNoticeKey(kind: "demo" | "host", version: string | null): string {
  return `${kind}::${version ?? "unknown"}`;
}

export function readDismissedUpdate(): string | null {
  try {
    return localStorage.getItem(UPDATE_DISMISS_KEY);
  } catch {
    return null;
  }
}

export function rememberDismissedUpdate(key: string): void {
  try {
    localStorage.setItem(UPDATE_DISMISS_KEY, key);
  } catch {
    /* storage unavailable — dismissal lasts for this view only */
  }
}
