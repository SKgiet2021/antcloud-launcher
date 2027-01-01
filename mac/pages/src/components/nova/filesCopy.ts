export const FILE_TRAY_SEND_TITLE = "Files to your PC";
export const FILE_TRAY_RECEIVE_TITLE = "Files from your PC";
export const FILE_TRAY_BOTH_TITLE = "Files";
/** Kept for the sending-only title. */
export const FILE_TRAY_TITLE = FILE_TRAY_SEND_TITLE;
export const HELPER_OLD_FILES =
  "The helper on your cloud PC needs an update before it can take files.";

export const FILES_FROM_PC_TITLE = "Files from your PC";
export const FILES_FROM_PC_LINE =
  "Put a file in Downloads > To Mac on your PC. It lands in Downloads > From PC on this Mac.";
export const HELPER_OLD_FROM_PC =
  "The helper on your cloud PC needs an update before it can send files.";
export const SKIPPED_FOLDERS = "Folders can't be sent. Zip it first.";
export const OPEN_FOLDER = "Open folder";
export const ON_YOUR_MAC = "On your Mac";
export const SHOW_IN_FINDER = "Show in Finder";
export const TRY_AGAIN = "Try again";

/** Which heading fits the directions that have something to show. */
export function fileTrayTitle(sending: boolean, receiving: boolean): string {
  if (sending && receiving) return FILE_TRAY_BOTH_TITLE;
  if (receiving) return FILE_TRAY_RECEIVE_TITLE;
  return FILE_TRAY_SEND_TITLE;
}

/** One plain sentence for a file that did not arrive from the PC. */
export function fileReceiveErrorText(error?: string | null): string {
  switch (error) {
    case "connection":
      return "The connection stopped. The file did not arrive.";
    case "noRoom":
      return "There isn't enough room on your Mac.";
    case "changed":
      return "The file changed on your PC while it was coming.";
    case "gone":
      return "The file is no longer on your PC.";
    case "unwritable":
      return "Antcloud can't save to Downloads > From PC.";
    default:
      return "The file did not arrive. Try again.";
  }
}

/** One plain sentence for a file that did not arrive. */
export function fileErrorText(error?: string | null): string {
  switch (error) {
    case "folder":
      return "Folders can't be sent. Zip it first.";
    case "notFound":
      return "The file was not found.";
    case "unreadable":
      return "The file cannot be read.";
    case "notConnected":
      return "Your PC is not connected yet.";
    case "pcOff":
      return "Your PC is off. Start it and its stream first.";
    case "helperOld":
      return HELPER_OLD_FILES;
    case "noRoom":
      return "There isn't enough room on your PC.";
    case "connection":
      return "The connection stopped. The file was not sent.";
    case "unconfirmed":
      return "The connection stopped at the very end. Look in Downloads\\From Mac before you send it again.";
    case "changed":
      return "The file changed while it was being sent. Send it again.";
    case "changedSaved":
      return "It changed while it was being sent. The copy on your PC may be incomplete. Send it again.";
    case "badName":
      return "The name cannot be used on a PC. Rename it and try again.";
    case "cancelled":
      return "Cancelled.";
    default:
      return "The file was not sent. Try again.";
  }
}

/** The stream overlay note for a drop that was refused before it began. */
export function fileFailureNote(error?: string | null): string {
  switch (error) {
    case "folder":
      return "Not sent: folders can't be sent. Zip it first.";
    case "notFound":
      return "Not sent: the file was not found.";
    case "unreadable":
      return "Not sent: the file cannot be read.";
    case "notConnected":
      return "Not sent: your PC is not connected yet.";
    case "pcOff":
      return "Not sent: your PC is off. Start it and its stream first.";
    case "helperOld":
      return "Not sent: the helper on your PC needs an update.";
    case "noRoom":
      return "Not sent: there isn't enough room on your PC.";
    case "connection":
      return "Not sent: the connection stopped.";
    case "badName":
      return "Not sent: the name cannot be used on a PC.";
    default:
      return "Not sent: the file was not sent. Try again.";
  }
}
