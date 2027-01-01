import { ERRORS, errorDef } from "./errors";
import { mapHostError } from "./errorMap";

const SAYS: Record<string, string> = {
  notNow: "Your cloud PC can't be started right now.",
  notStreaming: "There is no stream at the moment.",
  gameMissing: "This game is not on your cloud PC any more.",
  gamesUnavailable: "The games are not available right now.",
  linkSignInUnavailable: "No sign-in is needed right now.",
  micUnavailable: "The microphone is not available right now.",
  recordingMissing: "The video is not there any more.",
  recordingUnavailable: "Recording is not available right now.",
  secondDisplayUnavailable: "This version does not include the second display.",
};

/** Stop was pressed on a reconnect offer: this Mac was never connected to the PC. */
export const STOP_NOT_CONNECTED =
  "This Mac is not connected to your PC, so it could not stop it. Connect first and then stop it, or stop it on the device that is streaming it.";

/** Stop was pressed with the connection to the server gone; the PC turns itself off in time. */
export const STOP_NOT_SENT =
  "The stop may not have reached your PC. Without a connection it usually turns itself off after about 90 seconds.";

/** What to say when a call to the app failed. The app answers with a sentence or
 *  with a code such as "offline"; a code is never shown as it is. */
export function failureText(error: unknown, fallback = "Try again."): string {
  const text = (error instanceof Error ? error.message : typeof error === "string" ? error : "").trim();
  if (!text) return fallback;
  if (/\s/.test(text)) return text;
  if (Object.hasOwn(SAYS, text)) return SAYS[text];
  const reason = mapHostError(text);
  return reason !== "unknown" && reason in ERRORS ? errorDef(reason).body : fallback;
}
