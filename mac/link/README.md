# Antcloud Link

Carries the clipboard and your list of games between this Mac and the cloud PC,
without a VPN adapter on either one.

It joins your private Tailscale network from inside one normal program.
The cloud PC gets no new network adapter, address, route or DNS setting.

## What goes through it

| Port | Used by |
|---|---|
| TCP 47811 | clipboard agent |
| TCP 47812 | list of installed games and desktop shortcuts, and opening one of them; the assistant's actions (below) |

On this Mac the helper opens only those two TCP ports on 127.0.0.1; it opens
no UDP ports. The second display is not carried by Antcloud Link on the Mac.

Nothing else on the cloud PC can be reached through it. Only devices signed in
to the same Tailscale account are let in.

Port 47812 is answered by this program itself and only through the link; nothing
listens for it on the cloud PC's own network. It can open only what is in its
own list (Steam, Epic, desktop shortcuts), never a path or command sent to it.

An assistant on your Mac (Vega Pilot) can use the same port, but only after you
said yes in a box on the cloud PC. It can then open an app from the Start menu, a
game, one of your own six folders (Desktop, Documents, Downloads, Pictures,
Music, Videos), a settings page or a web page, bring a window to the front, read
the names of the files in those folders, and change the volume and dark mode.
It can also search the top level of those six folders, rename or move a file
between them, move a file to the Recycle Bin, see how many items the Recycle Bin
holds, empty it (which removes what is in it for good) and open it. A delete
only recycles: if Windows would delete a file for good instead, the helper
refuses and the file stays. There is no way to send it a command or a path:
names with a slash, a colon, `..`, a trailing dot or space or a reserved device
name are refused, links are never followed, and hidden or system files,
`desktop.ini` and the programs that keep the PC reachable are left out. It also
leaves out uninstallers from its app lists. To take the yes back, delete
`%LOCALAPPDATA%\AntcloudLink\host\pc-key` and restart the PC.

It can also fill in boxes, choose from lists and set ticks in the front window,
and never in a password box. It can ask for the controls in the front window:
each one's kind, name and position as fractions of the main screen. To tell a
field's label from what stands in it, the helper checks the text inside itself
and throws it away: it is never sent back and never written to the log, and of
a password field not even the name is read. A read stops after 1.5 seconds if
the program does not answer, only one runs at a time, and `partial` in the
answer means that there may be more controls than the ones listed.

To see on the cloud PC whether this works, run in PowerShell, beside the normal
program if you like:

```
.\antcloud-link.exe host check-controls 5 | Out-Host
```

It waits 5 seconds, so you can bring a window to the front, reads that window
once and prints one line per step with its time, or the first step that failed
with Windows' error code. It prints numbers only, no titles, names or contents,
and changes nothing.

## Why it should not break a boot

- It is a normal program in the user's Startup folder. No driver, no service,
  no admin rights, so Windows and Antcloud start before it does.
- On the cloud PC it opens nothing until the main stream has been running for
  20 seconds, and stops again 30 seconds after the stream ends. It notices the
  stream by its ports (UDP 47998 to 48000).
- `check-windows.ps1` compares 13 groups of Windows settings before and after.

To get rid of it without the program: delete `Antcloud Link (host)` from the
Startup folder and restart.

## Use

- Cloud PC: in Windows PowerShell (no admin rights needed), run:
  `irm https://github.com/SKgiet2021/antcloud-launcher/releases/download/helper-1/setup.ps1 | iex`
  It downloads `antcloud-link.exe` from the same release, checks its SHA-256,
  copies it to `%LOCALAPPDATA%\AntcloudLink\bin\antcloud-link.exe`, and adds
  the `Antcloud Link (host).lnk` shortcut to the Startup folder.
- Once your stream is running, wait about half a minute. Then click the small
  arrow (^) next to the clock, right-click the round dot and choose Sign in.
  Use the same account as on the Mac.
- This Mac: nothing to install. The Antcloud app contains it, starts it hidden,
  and closes it with the app. Status and sign-in: Settings > PC helper.
- On the cloud PC, right-click the dot near the clock to sign in, turn it off or close it.
- "Start without waiting" skips the wait for the stream, for this run only.
- "Turn off" is remembered after a restart.
- Update on the cloud PC: run the same line again. The sign-in stays.
- Remove: `$env:ANTCLOUD_HELPER='remove'; irm https://github.com/SKgiet2021/antcloud-launcher/releases/download/helper-1/setup.ps1 | iex`.
  The program and shortcut are removed; the saved sign-in stays. With
  `'forget'` instead of `'remove'` the sign-in on that PC is deleted too, for
  example to use another account.

Windows Firewall may ask about it on first start. Allow is the best answer.

In the Tailscale admin page, turn off key expiry for both devices, or they need
a new sign-in after some months.

Status and log: `%LOCALAPPDATA%\AntcloudLink\host` on the cloud PC,
`~/Library/Application Support/AntcloudLink/client` on this Mac.

## When a direct connection is not possible

Tailscale's shared relays carry the clipboard fine but drop parts of large
video frames (8 to 16 % of the picture data in the tests). For the second
display, the backup road should be a Tailscale peer relay (UDP) on your own VPS.
Not set up or tested yet.

## Release for the cloud PC

`package/release.sh` builds the Windows helper on the Mac. It puts the SHA-256
of the helper into `setup.ps1`, and the SHA-256 of `setup.ps1` into the app,
which runs the script only when it is that one. Then commit, upload both files
from `mac/build/helper` to the release named in `setup.ps1`, and build the app.
After any change to `setup.ps1` do the same again, best under a new release
name: apps that are already out only accept the script they know.

## Build and test

The app's own build makes the part for this Mac. The helper for the cloud PC, built on a Mac:

```
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w -H windowsgui" -o build/antcloud-link.exe .
go test .
```

Quit Antcloud before the tests: one of them needs port 47812, which the app is using.

The tests use a fake Tailscale server and a fake cloud PC on this computer. By
default they use the relay path, which opens no port to the network. Set
`LINK_TEST_DIRECT=1` to test the direct path; on Windows that can bring up a
firewall question.
