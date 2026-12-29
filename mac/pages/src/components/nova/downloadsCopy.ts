import type { DownloadsStatus } from "@/bridge/types";

export const DOWNLOAD_GUARD_TITLE = "Turn off when downloads finish";
export const DOWNLOAD_GUARD_NOTE =
  "Watches Steam and Epic games only. Waits 5 minutes with no downloads and 10 minutes since anyone used your PC, tells you first, then turns your PC off. Your PC stays on if it cannot tell.";
export const HELPER_OLD_DOWNLOADS =
  "The helper on your cloud PC needs an update before it can watch downloads.";
export const NOTIFICATIONS_OFF_NOTE = "Turn on Mac notifications first, in Settings.";

export function formatCountdown(remainingMs: number): string {
  const totalSeconds = Math.max(0, Math.ceil(remainingMs / 1000));
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = totalSeconds % 60;
  return `${minutes}:${String(seconds).padStart(2, "0")}`;
}

/** What the guard says right now, or null when it is off. */
export function downloadGuardText(
  status: DownloadsStatus | null,
  now = Date.now(),
): { text: string; countdown: boolean; helperOld: boolean } | null {
  if (!status || status.phase === "off") return null;
  if (status.phase === "blocked") {
    switch (status.reason) {
      case "helperOld":
        return { text: HELPER_OLD_DOWNLOADS, countdown: false, helperOld: true };
      case "linkOff":
        return { text: "The PC helper is not connected. Your PC stays on.", countdown: false, helperOld: false };
      case "notifyFailed":
        return {
          text:
            "Couldn't show the warning, so your PC stays on. Allow notifications in System Settings, then turn this on again.",
          countdown: false,
          helperOld: false,
        };
      case "slept":
        return {
          text: "Your Mac slept, so your PC stays on. Turn this on again if you want.",
          countdown: false,
          helperOld: false,
        };
      case "stopFailed":
        return { text: "Your PC did not turn off. Stop it here.", countdown: false, helperOld: false };
      default:
        return { text: "Can't tell if a game is downloading. Your PC stays on.", countdown: false, helperOld: false };
    }
  }
  if (status.phase === "ask" || status.phase === "turningOff") {
    if (status.turnOffAt) {
      const remaining = Math.max(0, Date.parse(status.turnOffAt) - now);
      return { text: `Your PC turns off in ${formatCountdown(remaining)}.`, countdown: true, helperOld: false };
    }
    return { text: "Turning off your PC…", countdown: false, helperOld: false };
  }
  const steam = status.steam === "downloading";
  const epic = status.epic === "downloading";
  if (steam && epic) {
    return { text: "Steam and Epic are downloading.", countdown: false, helperOld: false };
  }
  if (steam) return { text: "Steam is downloading.", countdown: false, helperOld: false };
  if (epic) return { text: "Epic is downloading.", countdown: false, helperOld: false };
  if (status.phase === "watching") {
    return { text: "Ready. It turns off only after it sees a game downloading.", countdown: false, helperOld: false };
  }
  if (status.reason === "upload") {
    return { text: "A file is being sent to your PC. Your PC stays on until it is done.", countdown: false, helperOld: false };
  }
  if (status.quietLeftSec != null && status.quietLeftSec > 0) {
    return {
      text: `Nothing is downloading. ${formatCountdown(status.quietLeftSec * 1000)} left of 5 minutes.`,
      countdown: false,
      helperOld: false,
    };
  }
  return {
    text: "Someone is using your PC. It waits 10 minutes after the last key, mouse or controller use.",
    countdown: false,
    helperOld: false,
  };
}
