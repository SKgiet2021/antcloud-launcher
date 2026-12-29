export const FILE_TRAY_TITLE = "Files to your PC";
export const HELPER_OLD_FILES =
  "The helper on your cloud PC needs an update before it can take files.";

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
