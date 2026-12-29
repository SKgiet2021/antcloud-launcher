# Antcloud streaming client fork

This is our source fork of Moonlight-qt 6.1.0, rebuilt as the Antcloud client
for the launcher. The launcher accepts only its bundled `client\Antcloud.exe`;
there is no vendor-client fallback in Release builds.

## Build and deploy

```bat
cd tools\moonlight-qt
build-client.bat
```

The script calls `vcvars64.bat`, adds Qt 6.9.3 MSVC2022 x64 to `PATH`, runs
`qmake`, and builds a release binary with `jom`.

The staged, self-contained client is in `tools/moonlight-qt/deploy-antcloud`:

- executable: `deploy-antcloud/Antcloud.exe`
- build output: `build-client/app/release/Antcloud.exe`
- runtime dependencies: Qt 6.9.3, FFmpeg 8.1.3, SDL2 2.32.10, OpenSSL 3.5.9,
  libplacebo, AntiHooking

To refresh the deployment after a build:

```bash
cp build-client/app/release/Antcloud.exe deploy-antcloud/
windeployqt --dir deploy-antcloud --release --qmldir app ...
```

Use the same `windeployqt` flags as `scripts/build-arch.bat`, plus
`--no-compiler-runtime --no-sql --no-ffmpeg` as already configured for our
staging. `portable.dat` makes the client keep its settings beside the binary.

## Vendor-compatible behavior

Recovered from the installed 6.1.0 binary and its QML resources (see
`antcloud-clone/artifacts/vendor-client/`):

- CLI: `stream`, `quit`, `list`, `pair`; `--pin`, `--auto-pair` /
  `--no-auto-pair`, `--night` / `--no-night`, `--night-test`,
  `--minimum-latency 0-50`.
- Unpaired hosts are paired automatically when `--auto-pair` is enabled and
  `--pin` is supplied. Pairing state is broadcast over the local IPC pipe.
- `stream` keeps the client open and retries after “Failed to connect to
  Virtual PC” instead of dropping back to the launcher.
- Branding: `Antcloud` executable/product/company, `antcloud://` URL scheme,
  `antcloud-stream.com` / `antcloud-stream.org`, vendor update/compat/mapping
  endpoints, Antcloud Discord RPC app ID, Antcloud window titles and help text.
- Exact vendor QML under `app/gui`, including the vendor's launcher-oriented
  hidden PC grid/toolbar, pair auto-accept, inline retry message, and status
  overlay text.
- Ctrl-only hotkeys: F9 quit, F8 mouse-capture toggle, F10 fullscreen,
  F5 stats, F7 minimize, F6 paste text, F3 keyboard-grab toggle, F4 dismiss
  connection warning.
- macOS keeps Ctrl+F2 to Ctrl+F8 for itself outside full screen. On the Mac the
  same actions also work with Control-Option-Shift and a letter: Q leave, M
  microphone, K system keys, W dismiss warning, S stats, V paste text, D
  minimize, Z mouse capture, X full screen.
- The `(Press Ctrl+F4 to dismiss)` connection warning (on the Mac
  `Control-Option-Shift-W`) and follow-up
  “Connection Quality” line in the stats overlay.
- Night mode: vendor realtime API (`https://api.antcloud.co/api/realtime`),
  5-minute polling / 1-minute polling near the 09:00 cut-off, 15/10/5 minute
  warnings, test mode cycling every 3 seconds, and a five-minute grace period
  before disconnect.
- Local `antcloud-ipc` named pipe with `hello`, `ping`, `quit`, and state
  notifications.

## Verification performed

- Release build completes with zero compile/link errors.
- `Antcloud.exe --version` prints `Antcloud 6.1.0`.
- Windows metadata: file description `Antcloud Game Streaming Client`,
  product `Antcloud`, company `Antcloud Game Streaming Project`, original name
  `Antcloud.exe`.
- QML smoke test in Qt offscreen mode loads `qrc:/gui/main.qml` without
  missing-method/type errors. The only warnings are the same vendor warnings
  seen in the installed client's logs (`ToolTip must be attached to an Item`
  and the vendor `ErrorMessageDialog` `accept` TypeError).
- IPC smoke test: connecting to `\\.\pipe\antcloud-ipc` receives the hello
  object, answers `ping` with `pong`, and `quit` closes the client.
- Connection retry smoke test: a stream against an unreachable host logs
  `Failed to connect to Virtual PC` at 30 seconds and stays in the retry path
  rather than quitting.
- Live: the fork streams 1080p at 60 and 120 FPS, survives Ctrl+F9 →
  KeepAlive → Connect cycles, and records 1080p H.264/AAC. The launcher now
  bundles it at `<app>\client\Antcloud.exe` and prefers it over the vendor
  client; Program Files is only a fallback.

## Vega's line (Mac only)

The Antcloud app lets its helper Vega use the PC through this window, without
screen or accessibility permission on the Mac. On the same local socket, with
an `id` in every command and a `vega.reply` with that `id` as the answer:
`vega.begin`, `vega.look` (a JPEG of the newest picture), `vega.move`,
`vega.button`, `vega.scroll`, `vega.hscroll` (horizontal scrolling,
right positive), `vega.turn` (relative moves, integer `dx` and `dy` in
the short range), `vega.key`, `vega.text`, `vega.end`.
`vega.button` takes `left`, `right`, `middle`, `back` and `forward`.

- Only the process that started the client and that process's parent may connect.
- One run at a time. It ends after two quiet minutes, when the socket closes or
  when the stream ends, and then lets go of every key and button it holds.
- Pictures keep being decoded during a run, also while the window is hidden.
- `vega.hand` tells once that the person used the keyboard or mouse in the
  window. The small window only watches and never sends it.
- The log has the names of the commands, never typed text.

## Not yet verified

Night-mode countdowns against a real Night Plan (only `--night-test` is
possible on Supultimate), Win11-only aspect-ratio modes, and a physical
Xbox/PS5 controller smoke test. The controller path is stock Moonlight SDL2
input with the vendor's 516-entry gamecontrollerdb.
