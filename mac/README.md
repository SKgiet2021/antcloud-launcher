# Antcloud for the Mac

The launcher and stream window for one cloud gaming PC. It does everything the Windows app does. Needs a Mac with an Apple chip and macOS 26.

## Build

```bash
./build.sh --test
```

The app lands in `build/app.noindex/Antcloud.app`. Without `--test` it only builds. Then:

- `./install.sh` puts it into Applications.
- `./share.sh` makes `build/Antcloud-for-Mac.dmg`, to give to someone else. They need their own Antcloud account. Opened from there, the app installs itself as a small game (`app/Sources/Antcloud/Installer`).

 The app carries everything it needs; building it needs Xcode 26 and `brew install qt go node dotnet@10`.

## Parts

| Folder | What | Language |
|---|---|---|
| `app` | The Mac window: menus, title bar, notifications, keeps the Mac awake | Swift |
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
- Logs: `~/Library/Logs/AntCloud`. Settings and history: `~/Library/Application Support/Antcloud`. Recordings: `~/Movies/Antcloud`.
- To look at a page without the engine, open it with a state: `#/?state=KeepAlive`, `&failure=lost`, `&error=vmissue`, `&offline=1`. A debug build of the app takes `ANTCLOUD_ENGINE` and `ANTCLOUD_WEB_DIR` to try another engine or other pages.
- The page build drops `scale`, `translate` and `rotate` from a CSS rule that also sets `transform`.
- The logo is `app/Icon/antcloud-mark.svg`; both app icons are made from `app/Icon/AppIcon.icon`.
