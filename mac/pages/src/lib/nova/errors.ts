import type { ErrorReason } from "./types";
import { deviceName, isMac } from "./platform";

export type ErrorAction =
  | "retry-start"
  | "retry-connect"
  | "stop"
  | "back"
  | "login"
  | "settings"
  | "plans"
  | "queue"
  | "update"
  | "install"
  | "support"
  | "takeover"
  | "notify"
  | "vpn"
  | "logs";

export interface ErrorDef {
  code: string;
  title: string;
  body: string;
  detail: string;
  actions: Array<{ label: string; kind: "primary" | "quiet" | "warn"; act: ErrorAction }>;
}

/** Problems that mean the PC is off. */
const PC_IS_OFF: ReadonlySet<ErrorReason> = new Set([
  "planRequired",
  "planExpired",
  "planover",
  "daytime",
  "accountDisabled",
  "notRunning",
]);

export function errorMeansPcIsOff(reason: ErrorReason): boolean {
  return PC_IS_OFF.has(reason);
}

export const ERROR_ORDER: ErrorReason[] = [
  "planRequired",
  "planExpired",
  "planover",
  "daytime",
  "dual",
  "serversfull",
  "vmissue",
  "vmnotfound",
  "videonotstarting",
  "wrongToken",
  "accountDisabled",
  "maintenanceFull",
  "maintenancePartial",
  "clientMissing",
  "vpnMissing",
  "compatibility",
  "offline",
  "settingsNotSaved",
  "notRunning",
  "unknown",
];

export const ERRORS: Record<ErrorReason, ErrorDef> = {
  planRequired: {
    code: "ERR PLAN_REQUIRED",
    title: "Choose a plan to start",
    body: "This account has no plan yet, so there is no time to use. Pick a plan and you can start right away.",
    detail: "host · plan lookup returned empty",
    actions: [
      { label: "View plans", kind: "primary", act: "plans" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  planExpired: {
    code: "ERR PLAN_EXPIRED",
    title: "Your plan has expired",
    body: "The last renewal didn't go through. Your time comes back as soon as the plan is renewed.",
    detail: "billing · subscription lapsed",
    actions: [
      { label: "Renew plan", kind: "primary", act: "plans" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  planover: {
    code: "ERR PLAN_EMPTY",
    title: "Your plan time has run out",
    body: "Your PC stopped because the time was used up. Everything on its disk is saved. The home screen shows when your plan resets.",
    detail: "metering · balance reached 0 min",
    actions: [
      { label: "Go home", kind: "primary", act: "back" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  daytime: {
    code: "ERR DAYTIME",
    title: "Your night plan is closed right now",
    body: "It runs from 00:30 to 09:35, so your PC can't start outside those hours. None of your time was used.",
    detail: "metering · night plan used outside 00:30–09:35",
    actions: [
      { label: "Go home", kind: "primary", act: "back" },
      { label: "View plans", kind: "quiet", act: "plans" },
    ],
  },
  dual: {
    code: "ERR DUAL_SESSION",
    title: "Another device is using your PC",
    body: "This account is already streaming on another device, so joining your PC wasn't possible. Close the other stream, then try again.",
    detail: "session · active lease on another device",
    actions: [
      { label: "Try again", kind: "primary", act: "retry-start" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  serversfull: {
    code: "ERR SERVERS_FULL",
    title: "Every Antcloud PC is in use",
    body: "All PCs in India are taken right now. Check again and Antcloud starts yours as soon as one is free.",
    detail: "capacity · 0 hosts free in India",
    actions: [
      { label: "Check again", kind: "primary", act: "retry-start" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  vmissue: {
    code: "ERR VM_FAULT",
    title: "Your PC didn't start",
    body: "Antcloud found a PC for you but it didn't come up properly. This usually passes. Trying again gets you a different one.",
    detail: "host · health check timed out after 30 s",
    actions: [
      { label: "Try again", kind: "primary", act: "retry-start" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  vmnotfound: {
    code: "ERR VM_NOT_FOUND",
    title: "Your PC couldn't be found",
    body: "Antcloud has no record of your PC at the moment. Starting again asks for it once more.",
    detail: "region book · no record for vol-7f3a",
    actions: [
      { label: "Start again", kind: "primary", act: "retry-start" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  videonotstarting: {
    code: "ERR VIDEO_NOT_STARTING",
    title: "The stream didn't open",
    body: "Your PC is on, but no picture arrived. It is usually the connection or the video format. Try again, or pick another format in stream settings.",
    detail: "stream · no first video packet within 10 s",
    actions: [
      { label: "Connect again", kind: "primary", act: "retry-connect" },
      { label: "Stop PC", kind: "warn", act: "stop" },
      { label: "Change stream settings", kind: "quiet", act: "settings" },
    ],
  },
  wrongToken: {
    code: "ERR AUTH_INVALID",
    title: "Please sign in again",
    body: "Your sign-in has expired. Nothing is wrong with this PC.",
    detail: "auth · refresh returned 401",
    actions: [
      { label: "Sign in again", kind: "primary", act: "login" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  accountDisabled: {
    code: "ERR ACCOUNT_DISABLED",
    title: "Your account is suspended",
    body: "Antcloud has blocked sign-in for this account. Their support can tell you why and lift it.",
    detail: "account · status = suspended",
    actions: [
      { label: "Contact support", kind: "primary", act: "support" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  maintenanceFull: {
    code: "ERR MAINTENANCE",
    title: "Antcloud is in maintenance",
    body: "The India region is being worked on, so PCs can't start right now. We'll tell you when it's over.",
    detail: "region · maintenance, full — ETA 22:40",
    actions: [
      { label: "Notify me", kind: "primary", act: "notify" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  maintenancePartial: {
    code: "ERR MAINTENANCE_PARTIAL",
    title: "Part of Antcloud is in maintenance",
    body: "Fewer PCs are available, so starting may take longer. Everything else works.",
    detail: "region · maintenance, partial — 6 of 14 hosts up",
    actions: [
      { label: "Try to start anyway", kind: "primary", act: "retry-start" },
      { label: "Notify me", kind: "quiet", act: "notify" },
    ],
  },
  clientMissing: {
    code: "ERR CLIENT_MISSING",
    title: "Antcloud is incomplete",
    body: "A part of this app is missing. Install Antcloud again.",
    detail: "app · a required part is missing",
    actions: [
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  vpnMissing: {
    code: "ERR TUNNEL_MISSING",
    title: "The tunnel isn't connected",
    body: "This network blocks the stream. The Antcloud tunnel goes around that. Turn it on and connect again.",
    detail: "network · UDP 47998–48000 unreachable",
    actions: [
      { label: "Open tunnel settings", kind: "primary", act: "vpn" },
      { label: "Connect again", kind: "quiet", act: "retry-connect" },
    ],
  },
  compatibility: {
    code: "ERR VERSION_MISMATCH",
    title: "This app needs an update",
    body: "Your cloud PC uses a newer version of the stream than this app. Updating takes under a minute.",
    detail: "protocol · client 4, host 5",
    actions: [
      { label: "Update client", kind: "primary", act: "update" },
      { label: "Go home", kind: "quiet", act: "back" },
    ],
  },
  offline: {
    code: "ERR OFFLINE",
    title: "Antcloud can't be reached",
    body: "Check your Wi-Fi or cable, then try again. If other websites open, Antcloud's own server is down: wait a few minutes.",
    detail: "network · no route to control plane",
    actions: [
      { label: "Try again", kind: "primary", act: "retry-start" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  serverProblem: {
    code: "ERR SERVER",
    title: "Antcloud's server has a problem",
    body: "It answered with an error, so your PC wasn't started. Your internet and your sign-in are fine. Wait a minute, then try again.",
    detail: "server · it answered with an error",
    actions: [
      { label: "Try again", kind: "primary", act: "retry-start" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  settingsNotSaved: {
    code: "ERR SETTINGS_NOT_SAVED",
    title: "Your stream settings weren't saved",
    body: "The change didn't go through, so the previous setting is still in use.",
    detail: "settings · host did not confirm the change",
    actions: [
      { label: "Back to stream settings", kind: "primary", act: "settings" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  notRunning: {
    code: "ERR NOT_RUNNING",
    title: "Your PC isn't on",
    body: "There was nothing to stop or connect to. Start it from Home when you want to use it.",
    detail: "session · no running machine",
    actions: [
      { label: "Go home", kind: "primary", act: "back" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
  unknown: {
    code: "ERR UNKNOWN",
    title: "Something went wrong",
    body: "We don't know this error. Try again. If it keeps coming back, the logs have the details.",
    detail: "unexpected · see diagnostics",
    actions: [
      { label: "Try again", kind: "primary", act: "retry-start" },
      { label: "Open logs", kind: "quiet", act: "logs" },
    ],
  },
};

/** The error for the current platform, localized where it talks about the person's computer. */
export function errorDef(reason: ErrorReason, mac = isMac()): ErrorDef {
  const def = ERRORS[reason] ?? ERRORS.unknown;
  if (!mac) return def;
  const device = deviceName(true);
  if (reason === "wrongToken") {
    return {
      ...def,
      body: `Your sign-in has expired. Nothing is wrong with ${device}.`,
    };
  }
  if (reason === "compatibility") {
    // The Mac app has nothing to download in Settings.
    return {
      ...def,
      actions: def.actions.filter((action) => action.act !== "update"),
    };
  }
  return def;
}

/** Docs blurb shown on the dev matrix. */
export const ERROR_NOTES: Record<ErrorReason, string> = {
  planRequired: "account without plan — plans CTA",
  planExpired: "renewal lapsed — renew CTA",
  planover: "auto-stop at 0 min — reset date shown",
  daytime: "night plan outside 00:30–09:35 — back / plans",
  dual: "another device is using your PC — join refused",
  serversfull: "queue join — booting screen with queue position",
  vmissue: "host health fail — retry reserves fresh host",
  serverProblem: "429 or 5xx from the service — wait, retry",
  vmnotfound: "record missing — re-register flow",
  videonotstarting: "no first packet — retry / settings",
  wrongToken: "401 — sign in again",
  accountDisabled: "suspended — support CTA",
  maintenanceFull: "region paused — notify me",
  maintenancePartial: "degraded — banner + try anyway",
  clientMissing: "app part missing — install Antcloud again",
  vpnMissing: "ports blocked — tunnel settings",
  compatibility: "protocol mismatch — update client",
  offline: "no route — retry / diagnostics",
  settingsNotSaved: "settings save unconfirmed — previous value kept",
  notRunning: "no active PC — nothing changed",
  unknown: "fallback — diagnostics CTA",
};
