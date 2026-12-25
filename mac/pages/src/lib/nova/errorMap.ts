import type { ErrorReason } from "./types";

/* ————————————————————————————————————————————————————————————————————————————
   Host error-string → UI ErrorReason mapper.

   The backend reports terse machine codes (`vmissue`, `serversfull`, …). The
   UI screens are keyed on ErrorReason. This mapper is the single translation
   point — total (never throws), case-insensitive, and tested.
   ———————————————————————————————————————————————————————————————————————————— */

const HOST_ERROR_MAP: Record<string, ErrorReason> = {
  daytime: "daytime",
  vmissue: "vmissue",
  vmfault: "vmissue",
  dual: "dual",
  dualsession: "dual",
  planover: "planover",
  planempty: "planover",
  serversfull: "serversfull",
  capacity: "serversfull",
  wrongtoken: "wrongToken",
  authinvalid: "wrongToken",
  videonotstarting: "videonotstarting",
  vmnotfound: "vmnotfound",
  accountdisabled: "accountDisabled",
  suspended: "accountDisabled",
  maintenancefull: "maintenanceFull",
  maintenance: "maintenanceFull",
  maintenancepartial: "maintenancePartial",
  clientmissing: "clientMissing",
  vpnmissing: "vpnMissing",
  tunnelmissing: "vpnMissing",
  compatibility: "compatibility",
  versionmismatch: "compatibility",
  offline: "offline",
  serverproblem: "serverProblem",
  planrequired: "planRequired",
  planexpired: "planExpired",
  settingsnotsaved: "settingsNotSaved",
  settingsnotapplied: "settingsNotSaved",
  notrunning: "notRunning",
  sessionnotrunning: "notRunning",
  vmnotrunning: "notRunning",
};

/** Map a host/backend error string to a UI ErrorReason. Unknown strings map
 *  to "unknown" — never throws, never invents a more specific reason. */
export function mapHostError(raw: unknown): ErrorReason {
  if (raw == null) return "unknown";
  const rawKey = String(raw).trim().toLowerCase();
  if (
    rawKey.includes("socket disconnected") ||
    rawKey.includes("transport close") ||
    rawKey.includes("socket error") ||
    rawKey.includes("connection reset") ||
    rawKey.includes("connection lost")
  ) {
    return "offline";
  }

  const inactive = rawKey.lastIndexOf("inactive:");
  const key = (inactive >= 0 ? rawKey.slice(inactive + "inactive:".length) : rawKey)
    .replace(/\s+/g, "")
    .trim();
  if (inactive >= 0 && key === "unknown") return "vmissue";
  return HOST_ERROR_MAP[key] ?? "unknown";
}
