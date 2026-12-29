# Antcloud for the Mac

The launcher and stream window for one cloud gaming PC. It does what the Windows app does, except the second display, which is still to come. The finished app needs a Mac with an Apple chip and macOS 26.

## Vega

Vega uses the cloud PC for the person, with an AI service they add themselves in **Settings > Vega**. `VegaKit` holds the thinking, the settings, the keys (Keychain, one per service and address) and the line to the stream window; `Vega` holds the floating bar and the voice. She sees and clicks through the stream window's own local socket, so macOS asks for no screen-recording or accessibility permission. `scripts/model-catalogue.py` renews the list of what known models can do.

## Build

You need a Mac with an Apple chip and

- Xcode 26 or later. If the build says it is missing although you have it, the smaller Command Line Tools are selected: `sudo xcode-select -s /Applications/Xcode.app`
- [Homebrew](https://brew.sh), and `brew install qtbase qtdeclarative qtsvg go node dotnet@10`

```bash
./build.sh          # builds everything
./build.sh --test   # runs all tests first, and stops if one fails
```

The app lands in `build/app.noindex/Antcloud.app` and carries everything it needs. The first build downloads its packages, and the folder grows to about 2 GB. Quit Antcloud before `--test`: it uses a port that the tests need.

Then:

- `./install.sh` puts it into Applications.
- `./share.sh` makes `build/Antcloud-for-Mac.dmg`, to give to someone else. They need their own Antcloud account. Opened from there, the app installs itself as a small game (`app/Sources/Antcloud/Installer`). This takes Python 3.10 or later: `brew install python`.

Last built from a fresh clone on 29 December 2026, with macOS 26.6.2, Xcode 26.0.1, Qt 6.12.1, Node 25.6.1, .NET 10.0.405 and Go 1.26, which fetches the version it needs by itself.

## Parts

| Folder | What | Language |
|---|---|---|
| `app` | The Mac window: menus, title bar, notifications, keeps the Mac awake. Vega is here too (`Sources/VegaKit`, `Sources/Vega`) | Swift |
| `pages` | Everything you see inside the window | Next.js, exported as plain files |
| `engine` | Sign-in, starting the PC, waiting line, settings, history, games, mic | .NET 10, runs hidden |
| `stream` | The stream window, a fork of moonlight-qt. Also records and takes screenshots | C++, Qt 6 |
| `link` | Carries text and the games list between the Mac and the cloud PC | Go |

The window starts the engine and talks to it over its input and output, one JSON line per message. The pages call `window.nova.invoke(method, payload)`; methods that start with `app.` stay in the window, the rest go to the engine. The engine starts the stream window and talks to it through a socket, `$TMPDIR/antcloud-ipc-<process id>`.

## Good to know

- **Password question after a new build.** The app is signed on this Mac without a certificate, so a changed engine counts as a new program and macOS asks once before it may read the saved sign-in. "Always Allow" ends it until the next build. A free Apple Development certificate in Xcode would end it for good.
- **Never replace the app while it runs.** `build.sh` refuses.
- The cloud PC turns itself off about a minute after its last stream closes. "Keep the PC on" works by keeping a small hidden stream.
- Only one launcher can use the PC at a time, so close the Windows app first.
- Logs: `~/Library/Logs/Antcloud`. Settings and history: `~/Library/Application Support/Antcloud`. Vega settings are in `vega.json` in the same folder; its keys are in the Keychain. Recordings: `~/Movies/Antcloud`.
- To look at a page without the engine, open it with a state: `#/?state=KeepAlive`, `&failure=lost`, `&error=vmissue`, `&offline=1`. A debug build of the app takes `ANTCLOUD_ENGINE` and `ANTCLOUD_WEB_DIR` to try another engine or other pages.
- The page build drops `scale`, `translate` and `rotate` from a CSS rule that also sets `transform`.
- The logo is `app/Icon/antcloud-mark.svg`; both app icons are made from `app/Icon/AppIcon.icon`.
