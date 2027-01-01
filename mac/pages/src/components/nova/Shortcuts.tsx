"use client";

import { fullScreenShortcut, hotkeyLabel, shortcut, usePlatform } from "@/lib/nova/platform";
import { HOTKEYS } from "@/lib/nova/types";
import { KeyCap } from "./ui";

/** The shortcuts of the stream window. On a Mac the letters come first, because
 *  the F keys need full screen. */
export function StreamShortcuts() {
  const mac = usePlatform();
  return (
    <table className="keys-tbl">
      {mac && (
        <thead>
          <tr>
            <th scope="col">In the stream</th>
            <th scope="col">Always works</th>
            <th scope="col">In full screen</th>
          </tr>
        </thead>
      )}
      <tbody>
        {HOTKEYS.filter((hotkey) => !(mac && hotkey.windowsOnly) && (mac || !hotkey.macOnly)).map((hotkey) => (
          <tr key={hotkey.keys}>
            <td>{hotkeyLabel(hotkey, mac)}</td>
            <td>
              <KeyCap>{shortcut(hotkey.keys, mac)}</KeyCap>
            </td>
            {mac && <td className="keys-also">{fullScreenShortcut(hotkey.keys, mac)}</td>}
          </tr>
        ))}
      </tbody>
    </table>
  );
}

type Keys = readonly (readonly [does: string, keys: string])[];

const APP_KEYS: Keys = [
  ["Connect, when your PC is ready", "Enter"],
  ["Ask Vega", "Ctrl+K"],
  ["Go home", "Esc"],
  ["Show this list", "F1"],
];

/** The same keys as in the menu bar (MenuBuilder.swift). */
const MAC_APP_KEYS: Keys = [
  ["Show the stream", "⌘0"],
  ["Send copied text to your PC", "⌘⇧V"],
  ["Start or stop recording", "⌘⇧R"],
  ["Pause or resume recording", "⌘⇧P"],
  ["Screenshot", "⌘⇧S"],
  ["Connect, when your PC is ready", "↩"],
  ["Home, History, Speed test, Logs", "⌘1 ⌘2 ⌘3 ⌘4"],
  ["Settings", "⌘,"],
  ["Ask Vega", "⌘K"],
  ["Ask Vega to do something", "⌃⌥Space"],
  ["Mute or unmute the microphone in a talk", "⌃⌥M"],
  ["Go back", "⌘["],
  ["Go home", "esc"],
  ["Full screen on or off", "⌃⌘F"],
  ["Show this list", "⌘/"],
];

/** The shortcuts of the launcher's own window. */
export function AppShortcuts() {
  const mac = usePlatform();
  return (
    <table className="keys-tbl">
      <thead>
        <tr>
          <th scope="col" colSpan={2}>
            In this window
          </th>
        </tr>
      </thead>
      <tbody>
        {(mac ? MAC_APP_KEYS : APP_KEYS).map(([does, keys]) => (
          <tr key={keys}>
            <td>{does}</td>
            <td>
              {keys.split(" ").map((key, i) => (
                <span key={key}>
                  {i > 0 && " "}
                  <KeyCap>{key}</KeyCap>
                </span>
              ))}
            </td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}
