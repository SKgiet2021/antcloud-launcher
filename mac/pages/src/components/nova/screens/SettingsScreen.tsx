"use client";

import { useState, type ReactNode } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import "../../../styles/screens/settings-dev.css";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { confirmActionDialog } from "@/lib/nova/stopDialog";
import { ScreenShell, Btn, KeyCap, Seg } from "../ui";
import { TimeOdometer } from "../Odometer";
import { failureText } from "@/lib/nova/failureText";
import { codecLabel, daysUntil, fmtDate, fmtDur, fmtPlanTotal, fmtRtt, presetLabel, streamLine } from "@/lib/nova/format";
import { CLIPBOARD_HOTKEY, type StreamPreset, type StreamSettings } from "@/lib/nova/types";
import { deviceName, shortcut, usePlatform } from "@/lib/nova/platform";
import { useLinkStatus } from "@/lib/nova/useLinkStatus";
import { BridgeMethods, isNovaBridge, type LinkStatus, type UpdateCheckResult } from "@/bridge/types";
import { StreamShortcuts } from "../Shortcuts";
import { DesktopAlertsSettings } from "./DesktopAlertsSettings";
import {
  LOCAL_BASELINE_VERSION,
  LOCAL_CUSTOM_REVISION,
  UPDATE_CHECK_FAILED_LABEL,
  updateCheckOutcome,
} from "../updateManager";

const LEAVE_OPTIONS: ReadonlyArray<{
  value: StreamSettings["leaveAction"];
  label: string;
  note: string;
}> = [
  { value: "Ask", label: "Ask me", note: "You choose each time." },
  {
    value: "Keep",
    label: "Keep the PC on",
    note: "The stream hides and the PC stays on. It uses plan time and as much data as streaming.",
  },
  { value: "Stop", label: "Stop the PC", note: "The PC shuts down." },
];

/** Most used first. */
const SECTIONS = [
  { id: "stream", label: "Stream" },
  { id: "clipboard", label: "Clipboard" },
  { id: "capture", label: "Recording" },
  { id: "hotkeys", label: "Shortcuts and controller" },
  { id: "app", label: "Alerts and motion" },
  { id: "account", label: "Account" },
  { id: "updates", label: "Updates" },
  { id: "help", label: "Help and logs" },
] as const;
type Section = (typeof SECTIONS)[number]["id"];

async function applyPresetWithFeedback(preset: StreamPreset): Promise<void> {
  try {
    const outcome: unknown = await Promise.resolve(nova.applyPreset(preset));
    if (outcome === false) {
      toast.error("Preset not applied", `${presetLabel(preset)} could not be applied. Try again.`);
    }
  } catch {
    toast.error("Preset not applied", `${presetLabel(preset)} could not be applied. Try again.`);
  }
}

function sectionFrom(value: unknown): Section | null {
  return SECTIONS.some((s) => s.id === value) ? (value as Section) : null;
}

/** Settings — an index on the left, one topic at a time on the right. */
export function SettingsScreen() {
  const location = useLocation();
  const requestedSection = sectionFrom((location.state as { section?: unknown } | null)?.section);
  const querySection = sectionFrom(new URLSearchParams(location.search).get("section"));
  const initialSection = requestedSection ?? querySection ?? "stream";
  return <SettingsScreenBody key={`${location.key}:${location.search}`} initialSection={initialSection} />;
}

function SettingsScreenBody({ initialSection }: { initialSection: Section }) {
  const [section, setSection] = useState<Section>(initialSection);
  return (
    <ScreenShell>
      <div className="set-wrap">
        <nav className="set-rail nova-rise" aria-label="Settings sections">
          {SECTIONS.map((s) => (
            <button key={s.id} type="button" data-on={section === s.id || undefined} onClick={() => setSection(s.id)}>
              {s.label}
            </button>
          ))}
        </nav>
        <div className="set-pane nova-scroll nova-rise-late" key={section}>
          {section === "stream" && <StreamPane />}
          {section === "clipboard" && <ClipboardPane />}
          {section === "capture" && <CapturePane />}
          {section === "hotkeys" && <HotkeysPane />}
          {section === "app" && <AppPane />}
          {section === "account" && <AccountPane />}
          {section === "updates" && <UpdatesPane />}
          {section === "help" && <HelpPane />}
        </div>
      </div>
    </ScreenShell>
  );
}

function PaneHead({ title, sub }: { title: string; sub?: string }) {
  return (
    <>
      <h1 className="set-h">{title}</h1>
      {sub && <p className="set-sub">{sub}</p>}
    </>
  );
}

function Row({
  title,
  note,
  below,
  value,
  children,
}: {
  title: string;
  note?: string;
  below?: ReactNode;
  value?: ReactNode;
  children?: ReactNode;
}) {
  return (
    <div className="set-row">
      <div className="set-row-txt">
        <b>{title}</b>
        {note && <span>{note}</span>}
        {below}
      </div>
      {value != null ? <span className="set-val">{value}</span> : children}
    </div>
  );
}

/** Counted from today: the number that came with the plan is as old as the last sign-in. */
function resetsIn(resetAt: Date, now: Date): string | undefined {
  const days = daysUntil(resetAt, now);
  if (days < 0) return undefined;
  return days === 0 ? "Today" : days === 1 ? "Tomorrow" : `${days} days from now`;
}

function AccountPane() {
  const nav = useNavigate();
  const n = useNova();
  const [leaving, setLeaving] = useState(false);
  if (!n.plan) return null;
  const resetAt = n.resetAt && n.resetAt.getFullYear() < 9999 ? n.resetAt : null;
  const nowMs = n.now.getTime();
  const cutoff = nowMs - 7 * 24 * 60 * 60 * 1000;
  const heldLast7Days = [...n.recent, ...n.archive].reduce((total, record) => {
    const started = record.start.getTime();
    return started >= cutoff && started <= nowMs ? total + record.held : total;
  }, 0);
  return (
    <>
      <PaneHead title="Account" />
      <div className="set-plan">
        <b>
          <TimeOdometer minutes={Math.ceil(n.remaining - 1e-6)} />
        </b>
        <span className="lab">left of {fmtPlanTotal(n.plan.totalMinutes)}</span>
      </div>
      <div className="set-group">
        <Row
          title="Plan"
          value={`${n.plan.planName}, ${n.plan.isPaid ? "paid" : "free"}`}
          note={n.plan.isNightPlan ? "Night plan, 00:30 to 09:35" : undefined}
        />
        <Row
          title="Resets"
          value={resetAt ? fmtDate(resetAt) : "Not reported"}
          note={resetAt ? resetsIn(resetAt, n.now) : undefined}
        />
        <Row title="Used so far" value={fmtDur(n.plan.usedMinutes)} />
        <Row
          title="Kept on, last 7 days"
          value={fmtDur(heldLast7Days)}
          note="Time your PC stayed on with the stream hidden. It counts like streaming."
        />
        <Row
          title="Name"
          value={[n.plan.accountName, n.plan.accountLastName].filter(Boolean).join(" ") || "—"}
        />
        <Row
          title="Email"
          value={n.plan.accountEmail ?? (n.demo ? "ada@nova.example" : "—")}
          note={n.plan.emailVerified ? "Verified" : "Not verified"}
        />
        <Row title="Location" value={n.plan.accountLocation ?? "—"} />
        <Row title="Cloud PC number" value={n.plan.vmId != null ? String(n.plan.vmId) : "—"} />
        <Row
          title="Account status"
          value={n.plan.accountInactive ? "Inactive" : "Active"}
          note={n.plan.subscriptionStatus ? `Plan: ${n.plan.subscriptionStatus.toLowerCase()}` : undefined}
        />
      </div>
      <div className="set-actions">
        <Btn
          variant="warn"
          disabled={leaving}
          aria-busy={leaving || undefined}
          onClick={async () => {
            const state = n.snapshot.state;
            const pcOn =
              state === "Starting" ||
              state === "Booting" ||
              state === "Ready" ||
              state === "Connecting" ||
              state === "Streaming" ||
              state === "KeepAlive";
            if (pcOn) {
              const approved = await confirmActionDialog({
                title: "Sign out and stop your PC?",
                body: "Signing out shuts your PC down and saves its disk. Save your open work first.",
                confirmLabel: "Sign out and stop",
              });
              if (!approved) return;
            }
            // With the PC on this takes some seconds: it is shut down first.
            setLeaving(true);
            try {
              await nova.logout();
              nav("/login", { replace: true });
            } catch (error) {
              toast.error("Not signed out", failureText(error));
            } finally {
              setLeaving(false);
            }
          }}
        >
          {leaving ? "Signing out…" : "Sign out"}
        </Btn>
        <Btn variant="ghost" onClick={() => nav("/history")}>
          See what each session used
        </Btn>
      </div>
    </>
  );
}

function StreamPane() {
  const nav = useNavigate();
  const n = useNova();
  const mac = usePlatform();
  const leaveKey = shortcut("Ctrl+F9", mac);
  const leaveOption = LEAVE_OPTIONS.find((o) => o.value === n.settings.leaveAction);
  const leaveNote =
    leaveOption?.value === "Keep" && n.snapshot.holdIsSmall
      ? "The stream hides and the PC stays on. It uses plan time, but hardly any data."
      : leaveOption?.note;
  return (
    <>
      <PaneHead title="Stream" />
      <div className="set-group">
        <Row title="Picture" note="Resolution, frame rate, quality, sound and mouse.">
          <span className="set-val-wrap">
            <span className="set-val">{streamLine(n.settings)}</span>
            <Btn variant="primary" className="btn-sm" onClick={() => nav("/stream-settings")}>
              Change
            </Btn>
          </span>
        </Row>
        <div className="set-row" role="radiogroup" aria-label={`When I leave the stream (${leaveKey})`}>
          <div className="set-row-txt">
            <b>When I leave the stream ({leaveKey})</b>
            <span>
              {leaveNote}
              {mac && " Closing or quitting the stream window counts too."}
            </span>
          </div>
          <div className="seg">
            {LEAVE_OPTIONS.map((option) => {
              const selected = n.settings.leaveAction === option.value;
              return (
                <button
                  key={option.value}
                  type="button"
                  role="radio"
                  aria-checked={selected}
                  className={selected ? "seg-opt seg-on" : "seg-opt"}
                  onClick={() => nova.setSettings({ leaveAction: option.value })}
                >
                  {option.label}
                </button>
              );
            })}
          </div>
        </div>
        <Row title="Ask before stopping the PC" note="So a wrong click can't end your session.">
          <SwitchLike checked={n.settings.confirmStop} onChange={(v) => nova.setSettings({ confirmStop: v })} label="Ask before stopping the PC" />
        </Row>
        {n.demo && (
          <Row title="Check before every start" note="Takes a couple of seconds.">
            <SwitchLike checked={n.settings.preflight} onChange={(v) => nova.setSettings({ preflight: v })} label="Preflight before start" />
          </Row>
        )}
      </div>
      <p className="set-sub set-foot">
        If the stream closes and nothing keeps the PC on, it shuts itself down after about 45 to
        90 s. It also stops when your plan time runs out.
      </p>
    </>
  );
}

function AppPane() {
  const n = useNova();
  const mac = usePlatform();
  return (
    <>
      <PaneHead title="Alerts and motion" />
      <DesktopAlertsSettings />
      <div className="set-group">
        <Row title="Less motion" note="Turns off the moving parts across the app.">
          <SwitchLike checked={n.settings.reduceMotion} onChange={(v) => nova.setSettings({ reduceMotion: v })} label="Reduce motion" />
        </Row>
        {n.demo && (
          <Row title={`Open Antcloud when ${deviceName(mac)} starts`} note="It never starts your cloud PC by itself.">
            <SwitchLike checked={n.settings.openAtLogin} onChange={(v) => nova.setSettings({ openAtLogin: v })} label="Open at login" />
          </Row>
        )}
      </div>
    </>
  );
}

function CapturePane() {
  const n = useNova();
  const mac = usePlatform();
  // A value set elsewhere stays visible instead of silently showing the nearest choice.
  const withCurrent = (values: number[], current: number) =>
    values.includes(current) ? values : [...values, current].sort((a, b) => a - b);
  const fps = withCurrent([30, 60, 120, 240], n.settings.recordFps);
  const bitrates = withCurrent([10_000, 20_000, 40_000, 80_000, 120_000], n.settings.recordBitrateKbps);
  const save = async (patch: Parameters<typeof nova.setSettings>[0]) => {
    try {
      const ok = await nova.setSettings(patch);
      if (ok === true) return;
    } catch {
      // Reported below, the same as an unconfirmed change.
    }
    toast.error("Recording setting not saved", "Try again.");
  };

  return (
    <>
      <PaneHead title="Recording" sub="Used the next time you record a stream. You start one from the Streaming page." />
      <div className="set-group">
        <Row title="Frame rate">
          <Seg
            options={fps.map(String)}
            value={String(n.settings.recordFps)}
            onChange={(v) => void save({ recordFps: Number(v) })}
            ariaLabel="Recording frame rate"
          />
        </Row>
        <Row title="Quality, Mbps" note="Higher looks sharper and takes more disk space.">
          <Seg
            options={bitrates.map((b) => String(b / 1000))}
            value={String(n.settings.recordBitrateKbps / 1000)}
            onChange={(v) => void save({ recordBitrateKbps: Number(v) * 1000 })}
            ariaLabel="Recording quality in Mbps"
          />
        </Row>
        <Row title={mac ? "Use the video hardware" : "Use the graphics card"} note={`Lighter on ${deviceName(mac)}. If it can't, the processor does it.`}>
          <SwitchLike checked={n.settings.recordHardware} onChange={(v) => void save({ recordHardware: v })} label="Hardware encoder" />
        </Row>
        <Row title="Record the sound of the stream">
          <SwitchLike checked={n.settings.recordSystemAudio} onChange={(v) => void save({ recordSystemAudio: v })} label="Record system audio" />
        </Row>
        <Row title="Record my microphone" note={mac ? "If macOS blocks the microphone, recording goes on without it." : "If Windows blocks the microphone, recording goes on without it."}>
          <SwitchLike checked={n.settings.recordMic} onChange={(v) => void save({ recordMic: v })} label="Record microphone" />
        </Row>
        <Row title="Screenshots as">
          <Seg
            options={["PNG", "JPEG"] as const}
            value={n.settings.screenshotFormat}
            onChange={(v) => void save({ screenshotFormat: v })}
            ariaLabel="Screenshot format"
          />
        </Row>
        <Row title="Saved in" value={mac ? "Movies/Antcloud" : "Videos\\Antcloud"} />
      </div>
    </>
  );
}

function HotkeysPane() {
  const nav = useNavigate();
  const mac = usePlatform();
  return (
    <>
      <PaneHead title="Shortcuts and controller" />
      <div className="set-group">
        <Row title="Controller" note="See your buttons and sticks move, and feel it rumble.">
          <Btn variant="quiet" className="btn-sm" onClick={() => nav("/controller")}>
            Test controller
          </Btn>
        </Row>
      </div>
      <div className="set-group">
        <StreamShortcuts />
      </div>
      <p className="set-sub set-foot">
        They can&apos;t be changed.
        {mac && " In a window macOS keeps most of the F keys for itself. ⌘/ also shows the shortcuts of this window."}
      </p>
    </>
  );
}

const LINK_STATE: Record<string, string> = {
  connected: "Connected",
  waiting: "Waiting for your cloud PC",
  starting: "Starting",
  "sign-in": "Sign in needed",
  error: "Problem, trying again",
  off: "Off",
};

/** The built-in link to the cloud PC. It follows the clipboard switch; a build without it shows nothing. */
function LinkRow() {
  const mac = usePlatform();
  const status = useLinkStatus();
  if (!status) return null;
  if (!status.available) {
    return mac && status.clipboardAccess === "denied" ? (
      <Row
        title="macOS does not let Antcloud read what you copy"
        note="Allow it in System Settings, Privacy & Security, Paste from Other Apps."
      />
    ) : null;
  }

  const signIn = async () => {
    const bridge: unknown = (window as unknown as { nova?: unknown }).nova;
    if (!isNovaBridge(bridge)) return;
    try {
      await bridge.invoke(BridgeMethods.linkSignIn);
    } catch {
      toast.error("Sign-in did not open", "Wait a few seconds and try again.");
    }
  };

  const signInNeeded = mac && status.state === "sign-in";
  return (
    <>
      <Row
        title="Link to your cloud PC"
        note={
          signInNeeded
            ? "Optional. Carries copied text and your list of games. It needs the Antcloud helper on your cloud PC and one sign-in with the same free Tailscale account on both."
            : "Carries the copied text and your list of games. It connects about 30 seconds after the stream starts."
        }
        below={
          signInNeeded ? (
            <span style={{ display: "block", marginTop: 4, opacity: 0.8 }}>
              Without it you can still send text: copy it on your Mac and press{" "}
              {shortcut(CLIPBOARD_HOTKEY, mac)} in the stream.
            </span>
          ) : undefined
        }
        value={status.canSignIn ? undefined : (LINK_STATE[status.state] ?? "Starting")}
      >
        <Btn onClick={() => void signIn()}>Sign in</Btn>
      </Row>
      {mac && status.clipboardAccess === "denied" && (
        <Row
          title="macOS does not let Antcloud read what you copy"
          note="Allow it in System Settings, Privacy & Security, Paste from Other Apps."
        />
      )}
    </>
  );
}

function ClipboardPane() {
  const n = useNova();
  const mac = usePlatform();
  return (
    <>
      <PaneHead title="Clipboard" sub={mac ? "Copy text on your Mac or your cloud PC and paste it on the other." : "Copy text on one PC and paste it on the other."} />
      <div className="set-group">
        <Row
          title={mac ? "Share copied text with your cloud PC" : "Share copied text between both PCs"}
          note="Everything you copy goes across while this is on, passwords included. Text only, no images."
        >
          <SwitchLike
            checked={n.settings.clipboardSync}
            onChange={(v) => nova.setSettings({ clipboardSync: v })}
            label={mac ? "Share copied text with your cloud PC" : "Share copied text between both PCs"}
          />
        </Row>
        <LinkRow />
        <Row title="Paste into the stream without sharing" note={`Sends only what you last copied on ${deviceName(mac)}.`}>
          <KeyCap>{shortcut(CLIPBOARD_HOTKEY, mac)}</KeyCap>
        </Row>
      </div>
    </>
  );
}

function UpdatesPane() {
  const n = useNova();
  const mac = usePlatform();
  const [checking, setChecking] = useState(false);
  const [updateResult, setUpdateResult] = useState<UpdateCheckResult | null>(null);
  const [updateStatus, setUpdateStatus] = useState<"unchecked" | "checking" | "available" | "current" | "failed">("unchecked");
  const [confirmingOpen, setConfirmingOpen] = useState(false);

  const checkForUpdates = async () => {
    if (checking) return;
    setChecking(true);
    setUpdateStatus("checking");
    setUpdateResult(null);
    try {
      const result = await nova.checkUpdate();
      const outcome = updateCheckOutcome(result);
      if (outcome === "failed") {
        setUpdateResult(result ?? null);
        setUpdateStatus("failed");
        toast.warn(UPDATE_CHECK_FAILED_LABEL, "Try again later.");
      } else if (outcome === "available" && result) {
        setUpdateResult(result);
        setUpdateStatus("available");
        toast.info(
          "Update available",
          result.latestVersion
            ? `Antcloud released version ${result.latestVersion}.`
            : "Antcloud released a new version.",
        );
      } else {
        setUpdateResult(result ?? null);
        setUpdateStatus("current");
        toast.ok("No update available", "Antcloud has not released a newer version.");
      }
    } catch {
      setUpdateStatus("failed");
      toast.warn(UPDATE_CHECK_FAILED_LABEL, "Try again later.");
    } finally {
      setChecking(false);
    }
  };

  const normalizedVersion = (version: string | undefined) => {
    const normalized = version?.trim();
    return !normalized || normalized.toLowerCase() === "unknown" ? null : normalized;
  };
  const currentVersionLabel = (version: string) => {
    return normalizedVersion(version) ?? "Version unknown";
  };
  const hostReportsUpdate = !n.demo && n.flags.updateAvailable;
  const hostAvailable =
    updateStatus === "available" || (updateStatus === "unchecked" && hostReportsUpdate);
  const hostStatus =
    updateStatus === "checking"
      ? "Checking…"
      : updateStatus === "failed"
        ? UPDATE_CHECK_FAILED_LABEL
        : hostAvailable
          ? "Update available"
          : updateStatus === "current"
            ? "No update available"
            : "Not checked";
  const hostLatestVersion =
    updateStatus === "checking"
      ? "Checking…"
      : updateStatus === "failed"
        ? "Not reported"
        : updateStatus === "current"
          ? updateResult?.latestVersion?.trim() || "Nothing newer"
          : hostAvailable
            ? updateResult?.latestVersion?.trim() ||
              normalizedVersion(n.client.latestVersion) ||
              "Not reported"
            : "Not checked";
  return (
    <>
      <PaneHead
        title="Updates"
        sub={
          n.demo
            ? "Updates install in the background and restart the app, never your cloud PC."
            : mac
              ? "This is a separate Mac app. Antcloud's own updates do not change it."
              : "This is your own version of Antcloud. Checking only tells you what Antcloud released. Nothing is installed automatically."
        }
      />
      <div className="set-group">
        <Row title={mac ? "This Mac app" : "Your version"} value={`Revision ${LOCAL_CUSTOM_REVISION}`} note={`Built on Antcloud ${LOCAL_BASELINE_VERSION}`} />
        <Row title="App" value={currentVersionLabel(n.launcherVersion)} />
        <Row title="Stream window" value={currentVersionLabel(n.client.version)} />
        <Row title={mac ? "Newest for Windows" : "Newest from Antcloud"} value={n.demo ? n.client.latestVersion : hostLatestVersion} />
        {n.client.updating && n.client.updateProgress != null ? (
          <Row
            title="Updating"
            note={n.demo ? "The app restarts itself when done." : undefined}
          >
            <div className="upd-bar" role="progressbar" aria-valuenow={n.client.updateProgress} aria-valuemin={0} aria-valuemax={100}>
              <div className="upd-fill" style={{ width: `${n.client.updateProgress}%` }} />
            </div>
          </Row>
        ) : (
          <Row
            title="Check for updates"
          >
            {/* Row renders value XOR children — the button rides with the value */}
            <span className="set-val-wrap">
              {!n.demo && updateStatus !== "unchecked" && <span className="set-val">{hostStatus}</span>}
              {n.demo ? (
                <Btn
                  variant="quiet"
                  className="btn-sm"
                  disabled={!n.flags.updateAvailable}
                  onClick={() => nova.runUpdate()}
                >
                  {currentVersionLabel(n.client.version) === "Version unknown"
                    ? "Version unknown"
                    : n.flags.updateAvailable
                      ? `Update to ${n.client.latestVersion}`
                      : "You're current"}
                </Btn>
              ) : (
                <>
                  {hostAvailable && !mac && (
                    <Btn variant="quiet" className="btn-sm" onClick={() => setConfirmingOpen(true)}>
                      Download installer
                    </Btn>
                  )}
                  <Btn variant="quiet" className="btn-sm" disabled={checking} onClick={() => void checkForUpdates()}>
                    {checking ? "Checking…" : "Check now"}
                  </Btn>
                </>
              )}
            </span>
          </Row>
        )}
      </div>
      {!n.demo && confirmingOpen && (
        <div className="set-sub upd-caution" role="alertdialog" aria-label="Confirm installer download">
          <p>
            Download Antcloud&apos;s own installer? It opens in your browser. If you run it, it may
            overwrite this version (revision {LOCAL_CUSTOM_REVISION}) and you lose the changes made to it.
            Nobody has tested the two together.
          </p>
          <div className="set-actions">
            <Btn variant="ghost" className="btn-sm" onClick={() => setConfirmingOpen(false)}>
              Cancel
            </Btn>
            <Btn
              variant="primary"
              className="btn-sm"
              onClick={() => {
                setConfirmingOpen(false);
                nova.openUpdate();
              }}
            >
              Download it
            </Btn>
          </div>
        </div>
      )}
    </>
  );
}

function HelpPane() {
  const nav = useNavigate();
  const n = useNova();
  const mac = usePlatform();
  const formats = n.demo
    ? ["Hevc", "Av1"]
    : n.capsKnown
      ? [n.caps.hevc && "Hevc", n.caps.av1 && "Av1", "H264"].filter((v): v is string => Boolean(v))
      : mac
        ? ["Hevc", "H264"]
        : [];
  return (
    <>
      <PaneHead title="Help and logs" sub="If something goes wrong, the logs say what happened. Passwords and keys are never shown or exported." />
      <div className="set-actions">
        <Btn variant="primary" onClick={() => nav("/logs")}>
          Open logs
        </Btn>
        <Btn
          variant="quiet"
          onClick={async () => {
            const result = await nova.exportDiagnostics();
            if (result.ok) {
              toast.ok("Report saved", result.path ?? "It is in the Antcloud diagnostics folder.");
            } else {
              toast.error("Report not saved", result.error ?? "Try again.");
            }
          }}
        >
          Save a report
        </Btn>
        <Btn variant="ghost" onClick={() => nav("/legal")}>
          Legal
        </Btn>
      </div>
      <div className="set-group">
        <Row title="Service" value={SERVICE_LABEL[n.flags.maintenance ?? ""] ?? "Unknown"} note={n.maintenanceMessage ?? undefined} />
        <Row title="Region" value={n.machine.region} />
        <Row title="Delay to your cloud PC" value={fmtRtt(n.machine.rttMs)} />
        <Row title={`Video formats ${deviceName(mac)} can play`} value={formats.length > 0 ? formats.map(codecLabel).join(", ") : "Not known yet"} />
        <Row title="Server clock" value={n.serverTime ? new Date(n.serverTime).toLocaleString("en-GB") : "—"} />
        {!mac && (
          <Row title="Windows test channel" value={n.windowsTest == null ? "Unknown" : n.windowsTest ? "On" : "Off"} />
        )}
        <Row title="Stream window file" value={n.client.path} note={`Fingerprint ${n.client.hash}`} />
        {n.demo && <Row title="Demo" value="Sample data" note="No real PC was started." />}
      </div>
    </>
  );
}

const SERVICE_LABEL: Record<string, string> = {
  none: "Working normally",
  partial: "Partly in maintenance",
  full: "In maintenance",
};

/* Small local switch so panes stay readable — same visual as the shared Toggle. */
function SwitchLike({ checked, onChange, label }: { checked: boolean; onChange: (v: boolean) => void; label: string }) {
  return (
    <button type="button" role="switch" aria-checked={checked} aria-label={label} className="sw" data-on={checked || undefined} onClick={() => onChange(!checked)}>
      <span className="sw-knob" />
    </button>
  );
}
