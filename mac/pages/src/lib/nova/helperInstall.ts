/** SHA-256 of mac/link/package/setup.ps1, filled in by release.sh next to it. The
 *  script checks the helper and this checks the script, so neither can be swapped. */
export const SETUP_SHA256 = "FB5111FAC6D4562DE688B7F88D5ADB9A11940E723216417223E7ED8B7FEAF210";

// The closing ";" keeps the line valid when it is typed twice in a row.
const SETUP =
  "$s=irm https://github.com/SKgiet2021/antcloud-launcher/releases/download/helper-2/setup.ps1;" +
  "if((Get-FileHash -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes(\"$s\")))).Hash" +
  ` -eq '${SETUP_SHA256}'){iex $s}else{'The setup file did not arrive as expected. Nothing was changed. ` +
  "Check the internet on this PC and try again. If that does not help, get the newest Antcloud.'};";

/** One line, typed into PowerShell on the cloud PC to install the helper. It
 *  starts as an install even if a remove line before it failed. */
export const HELPER_INSTALL_LINE = `$env:ANTCLOUD_HELPER='';${SETUP}`;

/** The same for removing the helper, together with its sign-in on that PC.
 *  The finally block takes the request away even if the download fails. */
export const HELPER_REMOVE_LINE = `$env:ANTCLOUD_HELPER='forget';try{${SETUP}}finally{$env:ANTCLOUD_HELPER='';};`;

const CONNECTED_KEY = "nova.helper.connected";
const ACCOUNT_CHANGED_KEY = "nova.helper.accountChanged";

/** True when the helper on the PC has answered before and was not removed since. */
export function helperWasConnected(): boolean {
  try {
    return localStorage.getItem(CONNECTED_KEY) === "1";
  } catch {
    return false;
  }
}

export function rememberHelper(connected: boolean): void {
  try {
    if (connected) localStorage.setItem(CONNECTED_KEY, "1");
    else localStorage.removeItem(CONNECTED_KEY);
  } catch {
    // Only the "Done" marks depend on it.
  }
}

/** True while the PC helper may still have the old account of this Mac. */
export function helperAccountChanged(): boolean {
  try {
    return localStorage.getItem(ACCOUNT_CHANGED_KEY) === "1";
  } catch {
    return false;
  }
}

export function rememberAccountChanged(changed: boolean): void {
  try {
    if (changed) localStorage.setItem(ACCOUNT_CHANGED_KEY, "1");
    else localStorage.removeItem(ACCOUNT_CHANGED_KEY);
  } catch {
    // Only the remove-first hint depends on it.
  }
}
