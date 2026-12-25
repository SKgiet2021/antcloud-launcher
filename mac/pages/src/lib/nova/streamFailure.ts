import { deviceName } from "./platform";

/**
 * Why a stream ended by itself, in one or two plain sentences. The stream
 * window reports a single word; an unknown word gives no sentence at all.
 */
export function streamFailureText(kind: string | null | undefined, mac: boolean): string | null {
  switch (kind) {
    case "no-video":
      return "No picture came through. The network you are on may be blocking it.";
    case "weak-network":
      return "Your internet could not carry the picture. A lower quality in stream settings helps.";
    case "host":
      return "Your PC could not start the picture. Close any protected video open on it, or restart the PC.";
    case "encoder":
      return "Your PC could not make the picture in this format. Turn off high dynamic range or pick another resolution.";
    case "lost":
      return "The connection to your PC broke off.";
    case "unreachable":
      return `${mac ? "Your Mac" : "This PC"} could not reach your ${mac ? "" : "cloud "}PC. Check your internet.`;
    case "format":
      return `${deviceName(mac).replace("this", "This")} cannot play the chosen picture. Set the video format to Auto in stream settings.`;
    default:
      return null;
  }
}
