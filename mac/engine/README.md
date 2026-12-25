> Written for the Windows version and kept for its background. For the Mac, start at [`../README.md`](../README.md).

# AntcloudClone — Backend P0

Headless .NET 8 backend for a replacement Antcloud launcher. It implements the
account/session/streaming orchestration verified against the live service, with **TDD**,
unit tests and integration tests. The frontend is intentionally not included; it binds to
`ISessionController`.

**Status:** backend P0 + Windows WebView2 host implemented. **163 tests green**
(128 core + 35 integration). No live calls are made by the test suite.
Live 2026-10-27: keepalive through the real Socket.IO adapter (timeLeft 8763 -> 8762) **and**
a full connect/stream (`Starting -> Booting -> Ready -> Connecting -> Streaming`, timeLeft 8762,
then Cooldown) both succeeded with clean shutdown.

Live 2026-10-29 (Windows host): `status done` at **89 s**, Ready immediately, Streaming **22 s**
after Launch, then Cooldown → Idle in exactly **90 s** with Start re-enabled. Region India.
Trace: `%LOCALAPPDATA%\NOVA\bridge.log`.

See `P0_AUDIT.md` for the requirement-to-artifact/test map and explicit deferred items.

**Night handoff (2026-10-29):** see [`../HANDOFF_2026-10-29.md`](../HANDOFF_2026-10-29.md) for the
current state, the built stock Moonlight client, and the exact next steps. Do not restart the
app or start a stream without an explicit go-ahead.

---

## Quick start

The repository uses a portable SDK at `../tools/dotnet-sdk` (installed without admin).

```bash
cd antcloud-clone
DOTNET=../tools/dotnet-sdk/dotnet.exe

$DOTNET build AntcloudClone.sln
$DOTNET test AntcloudClone.sln
```

CLI (built executable):

```
src/AntcloudClone.Cli/bin/Debug/net8.0/AntcloudClone.Cli.exe --help
```

## Projects

| Project | Purpose |
|---|---|
| `src/AntcloudClone.Core` | Models, contracts, plan math, night/cooldown policy, launch args, session state machine, stream log parser, redaction, updates, diagnostics |
| `src/AntcloudClone.Infrastructure` | HTTP API client, Socket.IO adapter, DPAPI token store, vendor token importer, Qt client launcher, client hash probe, redacting log writer |
| `src/AntcloudClone.Cli` | Headless harness: doctor, import-token, login, me, keepalive, connect |
| `src/AntcloudClone.Desktop` | **Windows host:** WPF .NET 8 + WebView2, 27-method/10-event bridge, native shell; see `docs/DESKTOP_HOST.md` |
| `tests/AntcloudClone.Core.Tests` | Unit tests (TDD) |
| `tests/AntcloudClone.Integration.Tests` | API client, token store, importer, session flow, CLI-adjacent integration tests |
| `tests/AntcloudClone.TestSupport` | Fakes: API, socket, launcher/process, clock, token store, HTTP handler |

## UI contract

The frontend should bind to `AntcloudClone.Core.Contracts.ISessionController`:

```
States:  LoggedOut → Idle → Starting → Booting → Ready → Connecting → Streaming
         → KeepAlive → Cooldown → Error
Events:  SnapshotChanged, StreamStatusChanged, TimeLeftWarning
Commands: LoginWithRefresh, Login, SendOtp, LoginWithOtp, Logout,
          Start, Connect, EnableKeepAlive, Disconnect, Stop,
          CreateClipboardPasteCommand
```

Design rules baked in from the live validation:

- **`done` means the VM is booted.** The controller resolves the VM IP and moves to `Ready`
  on `done`; it does not wait for a client. The UI launches the client from `Ready`, which
  then produces `new_connection clients>=2`. Waiting for clients before exposing `Ready`
  deadlocks the launcher.
- **Never wait for `checkconnectionstatus` before launching the client.** Start the client
  immediately after `Ready`/`done`, poll in parallel, then emit `control video`.
- **Keepalive** = socket + `setstream` + `control video` with no client; this keeps the VM
  alive for more than 5 minutes (verified live for 6m32s) and burns plan minutes.
- **Closing the client is not a stop.** If the streaming window exits while `Streaming`, the
  controller parks the VM in `KeepAlive` (socket kept, `control video` re-sent) and the UI
  shows **Connect now**. Only the explicit End session / Stop actions end the VM.
- **30–45 s** to connect after `done`, or the server shuts the VM down; **45 s–1 min**
  cooldown after shutdown. The controller enforces a safe 90 s cooldown.
- `Authorization: JWT <token>` (not Bearer). `/users/me` returns `{ "user": ... }`.
- `/vm/vmauth` returns `{ message, data: { status: true } }`; the parser handles that shape.
- The server sends `control {"timeLeft": N}`; the controller updates the live counter and
  raises 15/10/5/1-minute warnings; at `0` it stops the session.

## P0 coverage

| P0 item | Status | Evidence |
|---|---|---|
| Email/password login | Done | `SessionController.LoginAsync`, `AntcloudApiClient.LoginAsync`, tests |
| Phone OTP login | Done | `SendOtpAsync`, `LoginWithOtpAsync`, API client tests |
| Refresh-token auto-login + rotation | Done | `LoginWithRefreshAsync`, DPAPI store tests |
| Logout / token clear | Done | `LogoutAsync` + test |
| Plan name/status/renew/used/left | Done | `PlanCalculator`, tests |
| Live plan counter | Done | `ControlEvent.TimeLeft`, `TimeLeftWarning`, tests |
| Token security | Done | DPAPI `DpapiTokenStore`; raw file does not contain plaintext; test |
| Start VM / queue / boot status | Done | `StartAsync`, `status starting/done` → `Ready`; tests |
| Keep VM alive without client | Done | `EnableKeepAliveAsync`, live verified; tests |
| Connect / PIN / vmauth / client launch | Done | `ConnectAsync`, launch args, tests |
| Disconnect / stop / closestream | Done | `StopInternalAsync`, tests |
| Client window closed | Done | parks in KeepAlive, socket kept, Connect now; `Client_exit_while_streaming_parks_in_keepalive`, `Reconnect_after_client_exit_streams_without_rebooting` |
| Cooldown | Done | `CooldownPolicy`, safe 90 s, `EndCooldown` unlocks; errors never start one; tests |
| Session timer + 15/10/5/1 warnings + auto-stop at 0 | Done | `TimeLeftWarnings`, `ControlEvent`; tests |
| Night Plan start window guard | Done | `NightPlanPolicy`, `StartAsync`; tests |
| Night Plan auto-end at 09:35 | Server-enforced; start guard implemented | Server `inactive`/timeLeft; client timer is a frontend/monitor follow-up |
| Process supervision / kill tree | Done | `IClientProcess`, `SystemClientProcess`, client-exit test |
| VM IP in state | Done | `NewConnectionEvent`, tests |
| Single-session/`inactive` handling | Done | Error state + cleanup; test |
| All Qt CLI flags | Done | `LaunchArgumentBuilder`, extensive tests |
| Presets (LowLatency/Balanced/Quality/4K HDR/Competitive) | Done | `StreamPresets`, tests |
| Aspect ratios 16:9/16:10/21:9 and 360p/custom | Done | resolution maps, tests |
| App selection (`Desktop`, custom) | Done | CLI `--app`, launcher app name |
| Stream stats parsing (FPS/latency/bitrate/loss/connection) | Done backend | `StreamStatusParser`, controller event; tests |
| Clipboard PC → VM | Backend command | `ClipboardCommand` (`Ctrl+Alt+Shift+V`); OS input button is frontend |
| Network pre-flight / VPN detection | Done | `NetworkProbe`, `doctor`; tests |
| Diagnostics report | Done | `DiagnosticsBuilder`, CLI `doctor` |
| Log redaction / export | Done | `Redactor`, `RedactingLogWriter`; tests |
| Version monitor / client hash | Done | `UpdateMonitor`, `ClientProbe`, `KnownVersions`, CLI doctor |
| Security (no plaintext tokens/logs) | Done | DPAPI + redaction; tests |
| Unit + integration tests / TDD | Done | 163 tests, 0 failures |
| Live .NET keepalive smoke | Done | Real SocketIoSession + SessionController: Starting→Booting→KeepAlive, timeLeft 8763→8762, clean Cooldown |
| Live .NET connect/stream smoke | Done | Real QtClientLauncher + PIN/vmauth + Socket: Starting→Booting→Ready→Connecting→Streaming, timeLeft 8762, auto-stop to Cooldown |
| Windows WebView2 host | Done | WPF host, real host mode, no demo copy, bridge environment/logs/importSaved verified; app launches and loads the static UI |
| Built-in recorder | Done | `RecordingService` (WGC + H.264 hardware), system loopback + mic with privacy fallback, pause/resume excludes paused time, screenshot; `recording.*` bridge; Mission Control UI |

### Explicitly UI-bound or later (not backend P0)

- The visual UI (Figma/React/WebView2 or WPF) and its state binding.
- Global hotkeys, in-stream overlay, tray, notifications. The backend exposes the state and
  `StreamStatus`/`TimeLeftWarning` events they need.
- Local API hardening and code signing are release-phase items; the backend is an in-process
  library today, so there is no local HTTP attack surface yet.
- VM → PC clipboard (needs the VM-side agent; PC-side protocol/plumbing can be added later).
- Host capability detection (HDR/audio/4:4:4), adaptive quality/bandwidth test.
- Auto-reconnect/auto-retry policies (P1).
- Live contract suite against the production API (manual, tagged in a future iteration).
- VM-side app inspection.

## CLI harness

```
doctor [--deep]                 service version/maintenance, client hash/version, VPN, token, plan
import-token [--vendor-dir p]   import the official refresh token into the DPAPI store
export-vendor [--vendor-dir p]  write the rotated clone token back to the official format
login --email x                 password from ANTCLOUD_PASSWORD
me                              refresh + print plan
keepalive [--preset p] [--minutes n]
connect [--preset p] [--app a] [--client p]
```

`keepalive` and `connect` use the live service and **consume plan minutes**. The live
validation (login, plan, VM start, keepalive, video) was verified manually; see
`../tools/antcloud/ANTCLOUD_ANALYSIS.md` and `QT_CLIENT_ANALYSIS.md`.

## Update strategy

When Antcloud ships an update:

1. `doctor` flags a service/client version or hash change (`UpdateMonitor`).
2. Run the manual live compatibility suite / a real session.
3. Patch the versioned adapters (API DTO mapping, socket event mapping, launch args).
4. Release a signed clone update; never update silently.

Known-good values live in `KnownVersions` (`0.015` service, `6.1.0` client). The client probe
hashes the installed Qt client; a hash change is treated as a client change.

## Security notes

- Refresh tokens: DPAPI (CurrentUser), atomic file replace, never written in plaintext.
- All errors/logs pass through `Redactor` (JWTs, Authorization/refresh headers, PINs,
  tokens, cookies, email/phone fields).
- API client validates HTTP status and response shape; vmauth/checkconnection tolerate the
  server’s `400 {"connected":false}` not-ready response.
- The CLI reads the password from an environment variable; it is never printed or logged.
- No telemetry, no third-party services, no admin requirement.

## Tests

```
Passed: 128 (Core.Tests)
Passed:  35 (Integration.Tests)
Total:  163
```

The suite covers plan math, night/cooldown policy, every launch flag and preset, vmauth
shapes, stream log parsing, redaction, update comparison, network probe, diagnostics, DPAPI
round-trip, vendor token import, API headers/parsing, and the full session flow
(login → start → keepalive/connect → streaming → stop).
