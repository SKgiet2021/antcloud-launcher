# Antcloud Link

Carries the clipboard and your list of games between this Mac and the cloud PC,
without a VPN adapter on either one.

It joins your private Tailscale network from inside one normal program.
The cloud PC gets no new network adapter, address, route or DNS setting.

## What goes through it

| Port | Used by |
|---|---|
| TCP 47811 | clipboard agent |
| TCP 47812 | list of installed games and desktop shortcuts, and opening one of them |

On this Mac the helper opens only those two TCP ports on 127.0.0.1; it opens
no UDP ports. The second display is not carried by Antcloud Link on the Mac.

Nothing else on the cloud PC can be reached through it. Only devices signed in
to the same Tailscale account are let in.

Port 47812 is answered by this program itself and only through the link; nothing
listens for it on the cloud PC's own network. It can open only what is in its
own list (Steam, Epic, desktop shortcuts), never a path or command sent to it.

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

- Cloud PC: put `antcloud-link.exe` and `install.ps1` in one folder and run
  `powershell -ExecutionPolicy Bypass -File install.ps1`
- Your PC: nothing to install. The Antcloud app contains it (`link\antcloud-link.exe`),
  starts it hidden, and closes it with the app. Status and
  sign-in: Settings > Clipboard. (`-Side client` still installs it on its own.)
- Right-click the dot near the clock to sign in, turn it off or close it.
- "Start without waiting" skips the wait for the stream, for this run only.
- "Turn off" is remembered after a restart.
- Update on the cloud PC: run `install.ps1` again from the folder with the new
  `antcloud-link.exe`. The sign-in stays.
- Remove: `install.ps1 -Remove`. Add `-Forget` to delete the saved sign-in too.

Windows Firewall may ask about it on first start. Allow is the best answer.

In the Tailscale admin page, turn off key expiry for both devices, or they need
a new sign-in after some months.

Status and log: `%LOCALAPPDATA%\AntcloudLink\host` or `...\client`.

## When a direct connection is not possible

Tailscale's shared relays carry the clipboard fine but drop parts of large
video frames (8 to 16 % of the picture data in the tests). For the second
display, the backup road should be a Tailscale peer relay (UDP) on your own VPS.
Not set up or tested yet.

## Build and test

```
go build -trimpath -ldflags "-s -w -H windowsgui" -o build/antcloud-link.exe .   # the app's build copies this file
go test .
```

The tests use a fake Tailscale server and a fake cloud PC on this computer. By
default they use the relay path, which opens no port to the network. Set
`LINK_TEST_DIRECT=1` to test the direct path; on Windows that can bring up a
firewall question.
