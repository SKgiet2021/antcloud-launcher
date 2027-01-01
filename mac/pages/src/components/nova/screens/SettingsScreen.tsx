"use client";

import { useEffect, useState, type ReactNode } from "react";
import { Link, useLocation, useNavigate } from "react-router-dom";
import "../../../styles/screens/settings-dev.css";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { confirmActionDialog } from "@/lib/nova/stopDialog";
import { ScreenShell, Btn, KeyCap, Seg } from "../ui";
import { TimeOdometer } from "../Odometer";
import { failureText } from "@/lib/nova/failureText";
import { codecLabel, daysUntil, fmtDate, fmtDur, fmtPlanTotal, fmtRtt, presetLabel, streamLine } from "@/lib/nova/format";
import { CLIPBOARD_HOTKEY, type StreamPreset, type StreamSettings } from "@/lib/nova/types";
import { deviceName, shortcut, usePlatform } from "@/lib/nova/platform";
import {
  HELPER_INSTALL_LINE,
  HELPER_REMOVE_LINE,
  helperAccountChanged,
  helperWasConnected,
  rememberAccountChanged,
  rememberHelper,
} from "@/lib/nova/helperInstall";
import { useLinkStatus } from "@/lib/nova/useLinkStatus";
import { useFromPc } from "@/lib/nova/useFromPc";
import { BridgeMethods, isNovaBridge, type LinkStatus, type UpdateCheckResult } from "@/bridge/types";
import { StreamShortcuts } from "../Shortcuts";
import {
  FILES_FROM_PC_LINE,
  FILES_FROM_PC_TITLE,
  HELPER_OLD_FROM_PC,
  OPEN_FOLDER,
  SKIPPED_FOLDERS,
} from "../filesCopy";
import { DesktopAlertsSettings } from "./DesktopAlertsSettings";
import { GpuSettings } from "./GpuSettings";
import { ScheduleSettings } from "./ScheduleSettings";
import { VegaSettings } from "./VegaSettings";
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
  { id: "vega", label: "Vega", macOnly: true },
  { id: "clipboard", label: "Clipboard" },
  { id: "files", label: "Files", macOnly: true },
  { id: "gpu", label: "PC graphics card", macOnly: true },
  { id: "helper", label: "PC helper", macOnly: true },
  { id: "capture", label: "Recording" },
  { id: "schedule", label: "Ready at a time" },
  { id: "hotkeys", label: "Shortcuts and controller" },
  { id: "app", label: "Alerts and motion" },
  { id: "account", label: "Account" },
  { id: "updates", label: "Updates" },
  { id: "help", label: "Help and logs" },
] as const;
type Section = (typeof SECTIONS)[number]["id"];

/** Two minutes of a running stream with the link still waiting. */
const WAITING_CHECK_MS = 2 * 60 * 1000;
/** Without internet the link stays "starting" and says nothing about it. */
const STARTING_CHECK_MS = 20 * 1000;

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

function sectionFrom(value: unknown, mac: boolean): Section | null {
  const id = value === "pc-helper" ? "helper" : value;
  const match = SECTIONS.find((s) => s.id === id && (!("macOnly" in s) || mac));
  return match ? match.id : null;
}

function visibleSections(mac: boolean) {
  return SECTIONS.filter((s) => !("macOnly" in s) || mac);
}

/** Settings — an index on the left, one topic at a time on the right. */
export function SettingsScreen() {
  const mac = usePlatform();
  const location = useLocation();
  const requestedSection = sectionFrom((location.state as { section?: unknown } | null)?.section, mac);
  const querySection = sectionFrom(new URLSearchParams(location.search).get("section"), mac);
  const initialSection = requestedSection ?? querySection ?? "stream";
  return <SettingsScreenBody key={`${location.key}:${location.search}`} initialSection={initialSection} />;
}

function SettingsScreenBody({ initialSection }: { initialSection: Section }) {
  const mac = usePlatform();
  const [section, setSection] = useState<Section>(initialSection);
  return (
    <ScreenShell>
      <div className="set-wrap">
        <nav className="set-rail nova-rise" aria-label="Settings sections">
          {visibleSections(mac).map((s) => (
            <button key={s.id} type="button" data-on={section === s.id || undefined} onClick={() => setSection(s.id)}>
              {s.label}
            </button>
          ))}
        </nav>
        <div className="set-pane nova-scroll nova-rise-late" key={section}>
          {section === "stream" && <StreamPane />}
          {section === "vega" && mac && <VegaSettings />}
          {section === "clipboard" && <ClipboardPane />}
          {section === "files" && mac && <FilesPane />}
          {section === "gpu" && mac && <GpuSettings />}
          {section === "helper" && mac && <HelperPane />}
          {section === "capture" && <CapturePane />}
          {section === "schedule" && <ScheduleSettings />}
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
      <PaneHead title="Recording" sub="Recording settings are used the next time you record. Instant replay works while a stream is open; you start recording from the Streaming page." />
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
      <div className="set-group">
        <Row title="Instant replay" note="Keeps the last part of the stream so you can save it with a shortcut in the stream. Off keeps nothing.">
          <SwitchLike checked={n.settings.instantReplay} onChange={(v) => void save({ instantReplay: v })} label="Instant replay" />
        </Row>
        {n.settings.instantReplay && (
          <Row title="Save the last" note={`Press ${shortcut("Ctrl+Alt+Shift+R", mac)} in the stream. Kept in memory, up to 1 GB. At very high picture quality a replay can be shorter.`}>
            <Seg
              options={["30 seconds", "1 minute", "2 minutes"] as const}
              value={replayLengthLabel(n.settings.instantReplaySeconds)}
              onChange={(v) => void save({ instantReplaySeconds: replayLengthSeconds(v) })}
              ariaLabel="Instant replay length"
            />
          </Row>
        )}
      </div>
    </>
  );
}

function replayLengthLabel(seconds: number): "30 seconds" | "1 minute" | "2 minutes" {
  if (seconds === 30) return "30 seconds";
  if (seconds === 120) return "2 minutes";
  return "1 minute";
}

function replayLengthSeconds(label: "30 seconds" | "1 minute" | "2 minutes"): number {
  if (label === "30 seconds") return 30;
  if (label === "2 minutes") return 120;
  return 60;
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

async function requestLinkSignIn(): Promise<void> {
  const bridge: unknown = (window as unknown as { nova?: unknown }).nova;
  if (!isNovaBridge(bridge)) return;
  try {
    await bridge.invoke(BridgeMethods.linkSignIn);
  } catch {
    toast.error("Sign-in did not open", "Wait a few seconds and try again.");
  }
}

/** True once something has gone on for this long without a break. */
function useLasting(on: boolean, ms: number): boolean {
  const [lasting, setLasting] = useState(false);
  useEffect(() => {
    setLasting(false);
    if (!on) return;
    const timer = setTimeout(() => setLasting(true), ms);
    return () => clearTimeout(timer);
  }, [on, ms]);
  return on && lasting;
}

/** Why the sign-in page cannot open right now, or null when it can. */
function signInProblem(status: LinkStatus | null, startingLong: boolean): string | null {
  if (!status || status.canSignIn) return null;
  if (!status.available) return "This copy of Antcloud can't do this. Get the newest version.";
  switch (status.state) {
    case "starting":
      return startingLong
        ? "Still getting ready. Check the internet on this Mac."
        : "Getting ready. This takes a few seconds.";
    case "sign-in":
      return "The owner of this Tailscale account still has to approve this Mac on the Tailscale website.";
    case "error":
      if (
        status.detail &&
        /address\s+(?:is\s+)?already\s+in\s+use|only one usage of each socket address/i.test(status.detail)
      ) {
        return "Another copy of Antcloud or its helper is running on this Mac. Quit it or restart your Mac.";
      }
      return "That did not work, and Antcloud is trying again. Check the internet on this Mac.";
    default:
      return "This part of Antcloud is not running yet. If this stays, quit Antcloud and open it again.";
  }
}

function FilesPane() {
  const n = useNova();
  const { status, show } = useFromPc();
  const helperOld = status?.helper === "old";
  const skipped = status?.skipped ?? 0;
  return (
    <>
      <PaneHead title={FILES_FROM_PC_TITLE} />
      <div className="set-group">
        <div className="set-row">
          <div className="set-row-txt">
            <span>{FILES_FROM_PC_LINE}</span>
            {helperOld && (
              <span>
                {HELPER_OLD_FROM_PC}{" "}
                <Link className="set-link" to="/settings" state={{ section: "helper" }}>
                  PC helper settings
                </Link>
              </span>
            )}
            {skipped > 0 && <span>{SKIPPED_FOLDERS}</span>}
          </div>
          <SwitchLike
            checked={n.settings.filesFromPc !== false}
            onChange={(v) => void nova.setSettings({ filesFromPc: v })}
            label={FILES_FROM_PC_TITLE}
          />
        </div>
        <div className="set-actions">
          <Btn variant="quiet" className="btn-sm" onClick={() => void show()}>
            {OPEN_FOLDER}
          </Btn>
        </div>
      </div>
    </>
  );
}

function HelperPane() {
  const n = useNova();
  const mac = usePlatform();
  const status = useLinkStatus();
  const [signingIn, setSigningIn] = useState(false);
  const [signingOut, setSigningOut] = useState(false);
  const [remembered, setRemembered] = useState(helperWasConnected);
  const [accountChanged, setAccountChanged] = useState(helperAccountChanged);

  const streaming = n.snapshot.state === "Streaming";
  const state = status?.available ? status.state : undefined;
  const waiting = state === "waiting";
  const connected = state === "connected";
  const starting = state === "starting";
  const signedIn = waiting || connected;
  const account = status?.account;
  const waitingLong = useLasting(streaming && waiting, WAITING_CHECK_MS);
  const startingLong = useLasting(starting, STARTING_CHECK_MS);
  const problem = signingOut ? "Signing out. This takes a few seconds." : signInProblem(status, startingLong);
  // The PC only answers while it streams, so a finished setup is remembered.
  // One that stays silent during a long stream needs another look.
  const setUp = connected || (remembered && !waitingLong);

  useEffect(() => {
    if (!connected) return;
    rememberHelper(true);
    rememberAccountChanged(false);
    setRemembered(true);
    setAccountChanged(false);
  }, [connected]);

  const signIn = async () => {
    if (signingIn) return;
    setSigningIn(true);
    try {
      await requestLinkSignIn();
    } finally {
      setSigningIn(false);
    }
  };

  const signOut = async () => {
    const bridge: unknown = (window as unknown as { nova?: unknown }).nova;
    if (signingOut || !isNovaBridge(bridge)) return;
    const approved = await confirmActionDialog({
      title: "Use another account on this Mac?",
      body: "Antcloud signs out of Tailscale on this Mac. Then you sign in again with the account you want. Your PC needs the same one.",
      confirmLabel: "Sign out",
    });
    if (!approved) return;
    setSigningOut(true);
    try {
      await bridge.invoke(BridgeMethods.linkSignOut);
      // The PC may still have the old account.
      rememberHelper(false);
      rememberAccountChanged(true);
      setRemembered(false);
      setAccountChanged(true);
    } catch {
      toast.error("This Mac is still signed in", "Wait a few seconds and try again.");
    } finally {
      setSigningOut(false);
    }
  };

  const typeLine = async (line: string, name: string): Promise<boolean> => {
    if (!streaming) return false;
    const cmd = nova.createClipboardPasteCommand(line);
    const result = await nova.pasteToVm(cmd.text);
    if (result.ok) {
      toast.ok(`${name} line sent`, "Press Return in the PowerShell window on your PC.");
    } else {
      toast.error(`${name} line not sent`, result.message ?? "Try again.");
    }
    return result.ok;
  };

  const typeRemoveLine = async () => {
    if (!(await typeLine(HELPER_REMOVE_LINE, "Remove"))) return;
    rememberHelper(false);
    rememberAccountChanged(false);
    setRemembered(false);
    setAccountChanged(false);
  };

  const copyInstallLine = async () => {
    const clipboard = typeof navigator !== "undefined" ? navigator.clipboard : undefined;
    if (!clipboard || typeof clipboard.writeText !== "function") {
      toast.error("Copy failed", "The clipboard is unavailable.");
      return;
    }
    try {
      await clipboard.writeText(HELPER_INSTALL_LINE);
      // Without the helper the PC does not share the clipboard yet.
      toast.ok(
        "Install line copied",
        `Click the PowerShell window on your PC, then press ${shortcut(CLIPBOARD_HOTKEY, mac)}.`,
      );
    } catch {
      toast.error("Copy failed", "The clipboard is unavailable.");
    }
  };

  return (
    <>
      <PaneHead
        title="Set up your PC helper"
        sub="Lets Antcloud show the games on your PC and start them. Streaming works fully without it, so it is optional. You do this once, and it takes about five minutes."
      />
      <div className="set-helper-status" role="status" aria-live="polite">
        {connected ? (
          <span className="chip chip-mint">Your PC helper is connected</span>
        ) : (
          setUp &&
          signedIn && (
            <span>Your PC helper is set up. It connects about half a minute after your stream starts.</span>
          )
        )}
      </div>
      <ol className="set-steps" aria-label="PC helper setup steps">
        <li className="set-step" data-done={signedIn || undefined} data-state={signedIn ? "done" : "todo"}>
          <div className="set-step-body">
            <b>Sign in on this Mac</b>
            {signedIn ? (
              <>
                <p>This Mac is signed in{account && ` as ${account}`}. Your PC needs the same account.</p>
                <div className="set-step-actions">
                  <Btn
                    variant="quiet"
                    className="btn-sm"
                    disabled={signingOut}
                    aria-busy={signingOut || undefined}
                    onClick={() => void signOut()}
                  >
                    Use another account
                  </Btn>
                </div>
              </>
            ) : (
              <>
                <p>
                  A web page opens. Sign in there with Google, Microsoft or Apple, for example. That gives you a
                  free account at Tailscale, the service that joins this Mac and your PC. Remember what you
                  picked, because your PC needs the same account. Then come back here: this step turns to Done by
                  itself.
                </p>
                <div className="set-step-actions">
                  <Btn
                    variant="quiet"
                    className="btn-sm"
                    disabled={signingIn || signingOut || !status?.canSignIn}
                    aria-busy={signingIn || undefined}
                    onClick={() => void signIn()}
                  >
                    Sign in
                  </Btn>
                </div>
                <div aria-live="polite">{problem && <p className="set-step-note">{problem}</p>}</div>
              </>
            )}
          </div>
          <span className="set-step-state">{signedIn ? "Done" : starting ? "Checking" : "To do"}</span>
        </li>
        <li className="set-step" data-done={setUp || undefined} data-state={setUp ? "done" : "todo"}>
          <div className="set-step-body">
            <b>Install the helper on your PC</b>
            {streaming ? (
              <ol className="set-substeps">
                <li>
                  In the stream, click the Start button (the Windows logo at the bottom of the screen). Type
                  powershell and press Return. A window with a blinking line opens.
                </li>
                <li>
                  Come back here and press &quot;Type the install line&quot;. The line appears in that window.
                </li>
                <li>
                  Click that window and press Return. Within a few minutes it says &quot;The Antcloud helper is
                  running&quot;.
                </li>
              </ol>
            ) : (
              <p>Start your PC first and wait until you see its desktop. Then come back here.</p>
            )}
            <div className="set-step-actions">
              {accountChanged && (
                <Btn
                  variant="quiet"
                  className="btn-sm"
                  disabled={!streaming}
                  onClick={() => void typeRemoveLine()}
                >
                  Type the remove line
                </Btn>
              )}
              <Btn
                variant="quiet"
                className="btn-sm"
                disabled={!streaming}
                onClick={() => void typeLine(HELPER_INSTALL_LINE, "Install")}
              >
                Type the install line
              </Btn>
            </div>
            <details className="set-line">
              <summary>Show the line</summary>
              <div className="set-install">
                <code>{HELPER_INSTALL_LINE}</code>
                <Btn variant="quiet" className="btn-sm" onClick={() => void copyInstallLine()}>
                  Copy
                </Btn>
              </div>
            </details>
            <p className="set-step-note">
              {accountChanged
                ? "Your PC still has the old account. Type the remove line first, then the install line."
                : "It downloads the helper from this app's page on GitHub, checks it, and starts it. If Windows asks about the network, choose Allow. Not sure it worked? Do this step again, that is safe."}
            </p>
          </div>
          <span className="set-step-state">{setUp ? "Done" : "To do"}</span>
        </li>
        <li className="set-step" data-done={setUp || undefined} data-state={setUp ? "done" : "todo"}>
          <div className="set-step-body">
            <b>Sign in on your PC with the same account</b>
            <p>
              Wait about half a minute after step 2. Then click the small arrow (^) next to the clock on your PC,
              right-click the round dot and choose Sign in. No Sign in there yet? Wait a little and look again.
              {account && ` Use ${account} there too.`} Steps 2 and 3 turn to Done together.
            </p>
            <div className="set-step-notes" aria-live="polite">
              {waiting && !setUp && (
                <p className="set-step-note">It connects about 30 seconds after the stream starts.</p>
              )}
              {waitingLong && (
                <p className="set-step-note">
                  Still nothing? Check that both sides use the same account. The list of the round dot shows
                  the one on your PC when the helper is up to date. If no account is shown there, do step 2
                  again to update the helper. Is it the wrong one on this Mac? Press &quot;Use another
                  account&quot; in step 1. Is it the wrong one on your PC? Remove the helper below, then do
                  steps 2 and 3 again.
                </p>
              )}
            </div>
          </div>
          <span className="set-step-state">{setUp ? "Done" : "To do"}</span>
        </li>
      </ol>
      <div className="set-group">
        <Row
          title="Remove the helper from your PC"
          note={
            streaming
              ? "Open PowerShell on your PC as in step 2, press this button, then press Return there. This deletes the helper and its sign-in from your PC. Your games and files stay."
              : "Deletes the helper and its sign-in from your PC. Your games and files stay. Start your PC first."
          }
        >
          <Btn variant="quiet" className="btn-sm" disabled={!streaming} onClick={() => void typeRemoveLine()}>
            Type the remove line
          </Btn>
        </Row>
      </div>
      <p className="set-sub set-foot">
        Tailscale asks for a new sign-in after about six months. Then do step 1 or 3 again.
      </p>
    </>
  );
}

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

  const signInNeeded = mac && status.state === "sign-in";
  const setupNeeded = mac && (status.state === "sign-in" || status.state === "off");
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
          setupNeeded ? (
            <>
              {signInNeeded && (
                <span style={{ display: "block", marginTop: 4, opacity: 0.8 }}>
                  Without it you can still send text: copy it on your Mac and press{" "}
                  {shortcut(CLIPBOARD_HOTKEY, mac)} in the stream.
                </span>
              )}
              <span style={{ display: "block", marginTop: 4 }}>
                <Link className="set-link" to="/settings" state={{ section: "helper" }}>
                  Set up your PC helper
                </Link>
              </span>
            </>
          ) : undefined
        }
        value={status.canSignIn ? undefined : (LINK_STATE[status.state] ?? "Starting")}
      >
        <Btn onClick={() => void requestLinkSignIn()}>Sign in</Btn>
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
