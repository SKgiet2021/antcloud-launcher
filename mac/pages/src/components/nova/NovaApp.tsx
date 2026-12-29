"use client";

import { lazy, Suspense, useEffect, useRef, useState, type ReactNode } from "react";
import {
  HashRouter,
  Navigate,
  Route,
  Routes,
  useLocation,
  useNavigate,
} from "react-router-dom";
import { Frame } from "./Frame";
import { Chrome } from "./Chrome";
import { DevPanel } from "./DevPanel";
import { StartupUpdateNotice } from "./UpdateNotice";
import { MotionLayer } from "./MotionLayer";
import { NativeCommands } from "./NativeCommands";
import { NativeVega } from "./NativeVega";
import { FileDrop } from "./FileDrop";
import { GlobalLayer } from "./GlobalLayer";
import { nova, toast, useNova, useNovaEvents } from "@/lib/nova/useNova";
import { setConnectivityOverride } from "@/lib/nova/connectivity";
import { usePlatform } from "@/lib/nova/platform";
import { goStart, takeStartAgain } from "@/lib/nova/sessionActions";
import type { ErrorReason, Scenario, SessionState } from "@/lib/nova/types";

import { DashboardScreen } from "./screens/DashboardScreen";
import { LaunchScreen } from "./screens/LaunchScreen";
import { StreamSettingsScreen } from "./screens/StreamSettingsScreen";
import { StreamingScreen } from "./screens/StreamingScreen";
import { KeepAliveScreen } from "./screens/KeepAliveScreen";
import { CooldownScreen } from "./screens/CooldownScreen";
import { ErrorScreen } from "./screens/ErrorScreen";
import { GamesScreen } from "./screens/GamesScreen";
import { HistoryScreen } from "./screens/HistoryScreen";
import { SpeedtestScreen } from "./screens/SpeedtestScreen";
import { LogsScreen } from "./screens/LogsScreen";
import { SettingsScreen } from "./screens/SettingsScreen";
import { ControllerScreen } from "./screens/ControllerScreen";
import { LegalScreen } from "./screens/LegalScreen";
import { DevStatesScreen } from "./screens/DevStatesScreen";

const SCENARIOS: Scenario[] = ["mid", "low", "fresh", "brief"];

/** The login stage is route-split: its aurora stylesheet rides its own chunk. */
const LoginScreen = lazy(() =>
  import("./screens/LoginScreen").then((m) => ({ default: m.LoginScreen })),
);

/** Demo deep links: ?state=…&error=…&scenario=…&fast=1&night=1&queue=1&update=1&maintenance=full|partial&screen=… */
function QueryFlags() {
  const nav = useNavigate();
  const n = useNova();
  useEffect(() => {
    if (!n.demo) return;
    const read = () =>
      new URLSearchParams(window.location.hash.split("?")[1] ?? "");
    let lastApplied: string | null = null;
    const apply = () => {
      const raw = window.location.hash.split("?")[1] ?? "";
      // Deep-link params seed the demo once per unique param set — otherwise
      // they would fight the machine's own navigation on every hash change.
      if (raw === lastApplied) return;
      lastApplied = raw;
      const q = read();
      if (q.has("fast")) nova.setFlag({ fastClock: q.get("fast") === "1" });
      if (q.has("night")) nova.setFlag({ nightPlan: q.get("night") === "1" });
      if (q.has("queue")) nova.setFlag({ queueNextBoot: q.get("queue") === "1" });
      if (q.has("update")) nova.setFlag({ updateAvailable: q.get("update") === "1" });
      if (q.has("slow")) nova.setFlag({ slowStart: q.get("slow") === "1" });
      if (q.has("failure")) nova.setFlag({ streamFailure: q.get("failure") ?? undefined });
      const m = q.get("maintenance");
      if (m === "none" || m === "partial" || m === "full")
        nova.setFlag({ maintenance: m });
      if (q.has("offline"))
        setConnectivityOverride(
          q.get("offline") === "1" ? true : q.get("offline") === "0" ? false : null,
        );
      const sc = q.get("scenario");
      if (sc && SCENARIOS.includes(sc as Scenario)) nova.setScenario(sc as Scenario);
      const screen = q.get("screen");
      if (screen) nav(`/${screen.replace(/^\/+/, "")}`, { replace: true });
      const st = q.get("state");
      if (st) nova.setState(st as SessionState);
      const err = q.get("error");
      if (err) {
        nova.injectError(err as ErrorReason);
        nav(`/errors/${err}`, { replace: true });
      }
    };
    apply();
    window.addEventListener("hashchange", apply);
    return () => window.removeEventListener("hashchange", apply);
  }, [nav, n.demo]);
  return null;
}

/** Pages that say how the PC is right now. */
const STATE_PAGE = /^\/(launch|streaming|keepalive|cooldown|errors\/.*)$/;

/** Machine phase changes navigate the user to the phase's screen. */
function AutoNav() {
  const nav = useNavigate();
  const loc = useLocation();
  const n = useNova();
  const prev = useRef<SessionState | null>(null);
  const lastPath = useRef<string | null>(null);
  useEffect(() => {
    const s = n.snapshot.state;
    const comingHome = loc.pathname === "/" && lastPath.current !== null && lastPath.current !== "/";
    lastPath.current = loc.pathname;
    // The host then tells whether the PC is still on.
    if (s === "Error" && comingHome) nova.clearError();
    if (s === "LoggedOut") {
      prev.current = s;
      if (loc.pathname !== "/login" && loc.pathname !== "/legal") nav("/login", { replace: true });
      return;
    }
    const map: Partial<Record<SessionState, string>> = {
      Starting: "/launch",
      Booting: "/launch",
      Ready: "/launch",
      Connecting: "/launch",
      Streaming: "/streaming",
      KeepAlive: "/keepalive",
      Cooldown: "/cooldown",
      Error: `/errors/${n.snapshot.error ?? "unknown"}`,
    };
    const to = map[s];
    // One page takes the place of the other, so Back leaves the session with one press.
    const replace = STATE_PAGE.test(loc.pathname);
    const previous = prev.current;
    prev.current = s;
    if (previous === s) {
      // Back can lead to the page of a state that is over. The launch page looks after itself.
      if (!n.demo && replace && loc.pathname !== "/launch" && loc.pathname !== to) nav(to ?? "/", { replace });
      return;
    }
    const progressOnly = previous === "Starting" && s === "Booting";
    if (to && loc.pathname !== to && !progressOnly) nav(to, { replace });
    // "Start over": the PC that hung is gone, so ask for a new one.
    const again = ["Booting", "Cooldown"].includes(s) ? false : takeStartAgain();
    if (s === "Idle" && again) goStart(nav);
    else if (s === "Idle" && ["/cooldown", "/login", "/streaming", "/keepalive"].includes(loc.pathname)) nav("/", { replace });
  }, [n.snapshot.state, n.snapshot.error, n.demo, loc.pathname, nav]);
  return null;
}

/** Runtime events become toasts — nothing pops without a reason. */
function RuntimeToasts() {
  useNovaEvents((e) => {
    switch (e.type) {
      case "warning":
        toast.warn(
          `${e.minutes} ${e.minutes === 1 ? "minute" : "minutes"} left on your plan`,
          "Your PC stops by itself when the time runs out. Save your work.",
        );
        break;
      case "planover":
        toast.error(
          "Your plan time has run out",
          "Your PC stopped and your disk is saved.",
        );
        break;
      case "ready-expired":
        toast.info(
          "Your PC turned itself off",
          "Nobody connected in time. You can start it again.",
        );
        break;
      case "offer-expired":
        toast.info("Your PC has turned off", "Press Start PC when you want it back.");
        break;
      case "pc-stopped":
        toast.warn("Your PC turned off", "Antcloud ended the session. You can start it again now.");
        break;
      case "cooldown-done":
        toast.ok("You can start your PC again");
        break;
      case "boot-done":
        toast.ok(
          "Your PC is ready",
          nova.state.schedule?.startedByTimer
            ? "It waits for you, and turns off later if you don't connect."
            : "Connect now, or it turns itself off after a short while.",
        );
        break;
      case "stream-started":
        toast.ok("Connected", "The stream has its own window.");
        break;
      case "update-done":
        toast.ok(`Antcloud updated to ${nova.state.client.version}`, "Restart complete.");
        break;
    }
  });
  return null;
}

function UpdateBridge() {
  useEffect(() => {
    const h = () => nova.runUpdate();
    window.addEventListener("nova-update", h);
    return () => window.removeEventListener("nova-update", h);
  }, []);
  return null;
}

/** The native title-bar back button dispatches this event; the SPA pops one
 *  route and falls back to the active machine (or home) on a deep link. */
function NativeBackBridge() {
  const nav = useNavigate();
  const location = useLocation();
  const n = useNova();
  useEffect(() => {
    const onBack = () => {
      // Do not pop out of the app or back onto the sign-in screen once the
      // user is on the dashboard.
      if (location.pathname === "/" || location.pathname === "/login") {
        return;
      }

      const idx = (window.history.state as { idx?: number } | null)?.idx ?? 0;
      if (idx > 0) {
        nav(-1);
        return;
      }

      const state = n.snapshot.state;
      const machineActive =
        state === "Ready" ||
        state === "Starting" ||
        state === "Booting" ||
        state === "Connecting" ||
        state === "Streaming" ||
        state === "KeepAlive";
      nav(machineActive ? "/launch" : "/");
    };
    window.addEventListener("nova-native-back", onBack);
    return () => window.removeEventListener("nova-native-back", onBack);
  }, [location.pathname, nav, n.snapshot.state]);
  return null;
}

function StartupSplash() {
  const mac = usePlatform();
  const [slow, setSlow] = useState(false);
  useEffect(() => {
    const timer = window.setTimeout(() => setSlow(true), 4000);
    return () => window.clearTimeout(timer);
  }, []);
  return (
    <div className="startup-splash" role="status" aria-live="polite">
      <div className="startup-splash-mark">ANTCLOUD</div>
      <p className="startup-splash-sub">Waking your launcher…</p>
      {/* The first start after an update waits for the macOS password question. */}
      {mac && slow && (
        <p className="startup-splash-hint">
          If macOS asks about your Keychain, enter your Mac password and choose Always Allow.
        </p>
      )}
      <div className="startup-splash-bar" aria-hidden="true">
        <span />
      </div>
    </div>
  );
}

function HydrationGate({ children }: { children: ReactNode }) {
  const n = useNova();
  if (!n.hydrated) return <StartupSplash />;
  return <>{children}</>;
}

export default function NovaApp() {
  return (
    <HydrationGate>
      <HashRouter>
      <NativeBackBridge />
      <NativeCommands />
      <NativeVega />
      <QueryFlags />
      <AutoNav />
      <RuntimeToasts />
      <UpdateBridge />
      <GlobalLayer />
      <MotionLayer />
      <Frame label="Antcloud — personal cloud PC">
        <Routes>
          <Route
            path="/login"
            element={
              <Suspense fallback={null}>
                <LoginScreen />
              </Suspense>
            }
          />
          <Route path="/" element={<DashboardScreen />} />
          {/* One launch journey; legacy deep links land on the same screen. */}
          <Route path="/launch" element={<LaunchScreen />} />
          <Route path="/preflight" element={<Navigate to="/launch" replace />} />
          <Route path="/booting" element={<Navigate to="/launch" replace />} />
          <Route path="/ready" element={<Navigate to="/launch" replace />} />
          <Route path="/connecting" element={<Navigate to="/launch" replace />} />
          <Route path="/stream-settings" element={<StreamSettingsScreen />} />
          <Route path="/streaming" element={<StreamingScreen />} />
          <Route path="/keepalive" element={<KeepAliveScreen />} />
          <Route path="/cooldown" element={<CooldownScreen />} />
          <Route path="/errors/:reason" element={<ErrorScreen />} />
          <Route path="/games" element={<GamesScreen />} />
          <Route path="/history" element={<HistoryScreen />} />
          <Route path="/data" element={<Navigate to="/history" replace />} />
          <Route path="/speedtest" element={<SpeedtestScreen />} />
          <Route path="/logs" element={<LogsScreen />} />
          <Route path="/settings" element={<SettingsScreen />} />
          <Route path="/controller" element={<ControllerScreen />} />
          <Route path="/legal" element={<LegalScreen />} />
          <Route path="/dev/states" element={<DevStatesScreen />} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
        <Chrome />
        <FileDrop />
      </Frame>
      <StartupUpdateNotice />
      <DevPanel />
      </HashRouter>
    </HydrationGate>
  );
}
