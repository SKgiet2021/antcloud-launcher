"use client";

import { useContext, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { useLocation, useNavigate } from "react-router-dom";
import { ArrowLeft, Check, Eye, EyeOff, Loader2, TriangleAlert } from "lucide-react";
import "../../../styles/screens/login.css";
import { nova, useNova } from "@/lib/nova/useNova";
import { whileShown } from "@/lib/nova/onScreen";
import { TitleBarSlot } from "../Frame";
import { NovaMark } from "../NovaMark";
import { VegaFigure, type VegaMood } from "../VegaFigure";

type Mode = "in" | "otp" | "forgot";
type Busy = "" | "in" | "otp" | "forgot" | "import";

type AuthAction = "password" | "send-code" | "check-code" | "saved" | "reset";

/** The host's transport errors are detailed; the form needs one clear line. */
export function friendlyAuthError(error: unknown, fallback: string, action?: AuthAction): string {
  const raw = error instanceof Error ? error.message : typeof error === "string" ? error : fallback;
  const text = raw.trim();
  if (/keychain access/i.test(text)) {
    return "macOS did not open your saved sign-in. Try again and choose Always Allow, or sign in here.";
  }
  if (/no refresh token|no saved session|no stored session/i.test(text)) {
    return "There is no saved sign-in yet. Sign in here once.";
  }
  if (text === "offline") {
    return "Antcloud is still starting. Try again in a moment.";
  }
  if (/HTTP\s*429/i.test(text)) {
    return "Too many tries. Wait a few minutes, then try again.";
  }
  if (/HTTP\s*5\d\d|server error|service unavailable/i.test(text)) {
    return "Antcloud is having trouble right now. Try again in a moment.";
  }
  if (/network|timed out|timeout|ENOTFOUND|ECONN|fetch failed/i.test(text)) {
    return "The service couldn't be reached. Check your connection and try again.";
  }
  if (action === "saved") {
    if (/re-?auth|HTTP\s*40[013]|refresh failed|wrong ?token|expired|invalid/i.test(text)) {
      return "Your saved session expired. Sign in again to reconnect.";
    }
  }
  if (action === "password") {
    if (/HTTP\s*40[013]|invalid credentials|users\/login failed|invalid|wrong|expired/i.test(text)) {
      return "That email or password didn't match. Try again.";
    }
  }
  if (action === "reset") {
    if (/HTTP\s*40[013]|invalid|wrong|expired/i.test(text)) {
      return "That email didn't look right. Check it and try again.";
    }
  }
  if (action === "send-code") {
    if (/HTTP\s*40[013]|invalid|wrong|expired|phone|number|mobile/i.test(text)) {
      return "That phone number didn't look right. Check it and try again.";
    }
  }
  if (action === "check-code") {
    if (/HTTP\s*40[013]|invalid|wrong|expired|otp|code/i.test(text)) {
      return "That code didn't work. Request a new one.";
    }
  }
  return /HTTP\s*\d{3}|failed\./.test(text) ? fallback : text || fallback;
}

const SAVED_RETRY_MS = 5000;
const OTP_WAIT_MS = 30_000;

/** Seconds still to wait before a new code may be sent, never below zero. */
export function otpWaitSeconds(waitUntil: number | null, now: number): number {
  if (waitUntil == null) return 0;
  return Math.max(0, Math.ceil((waitUntil - now) / 1000));
}

/** Why a sign-in that is saved could not be used; null when there is none. */
function savedSignInProblem(error: unknown): "offline" | "server" | "refused" | null {
  const text = error instanceof Error ? error.message : String(error ?? "");
  if (/keychain access/i.test(text)) return "refused";
  if (/HTTP\s*(429|5\d\d)/i.test(text)) return "server";
  if (text.trim() === "offline" || /network|timed out|timeout/i.test(text)) return "offline";
  return null;
}

const emailOk = (v: string) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v.trim());

/** One column: Vega sits on the form and reacts to it. */
export function LoginScreen() {
  const nav = useNavigate();
  const location = useLocation();
  const n = useNova();
  const [mode, setMode] = useState<Mode>("in");
  const [email, setEmail] = useState(n.demo ? "ada@nova.example" : "");
  const [password, setPassword] = useState("");
  const [phone, setPhone] = useState(n.demo ? "+49 151 2345 6789" : "");
  const [otp, setOtp] = useState("");
  const [otpSent, setOtpSent] = useState(false);
  const [otpWaitUntil, setOtpWaitUntil] = useState<number | null>(null);
  const [otpNow, setOtpNow] = useState(() => Date.now());
  const [forgotSent, setForgotSent] = useState("");
  const [showPw, setShowPw] = useState(false);
  const [caps, setCaps] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState<Busy>("");
  const [shaking, setShaking] = useState(false);
  const [welcome, setWelcome] = useState<string | null>(null);
  const [pwFocus, setPwFocus] = useState(false);
  const emailRef = useRef<HTMLInputElement>(null);
  const timerRef = useRef<number | null>(null);
  const pathnameRef = useRef(location.pathname);
  pathnameRef.current = location.pathname;
  const otpWait = otpWaitSeconds(otpWaitUntil, otpNow);

  useEffect(() => {
    emailRef.current?.focus();
  }, []);

  useEffect(
    () => () => {
      if (timerRef.current != null) window.clearTimeout(timerRef.current);
    },
    [],
  );

  useEffect(() => {
    if (otpWaitUntil == null) return;
    setOtpNow(Date.now());
    if (Date.now() >= otpWaitUntil) return;
    let stop = () => {};
    stop = whileShown(() => {
      const now = Date.now();
      setOtpNow(now);
      if (now >= otpWaitUntil) stop();
    }, 1000);
    return stop;
  }, [otpWaitUntil]);

  const fail = (e: unknown, fallback: string, action: AuthAction) => {
    setErr(friendlyAuthError(e, fallback, action));
    setShaking(true);
  };

  const finish = (name: string) => {
    setWelcome(name);
    if (timerRef.current != null) window.clearTimeout(timerRef.current);
    timerRef.current = window.setTimeout(() => {
      timerRef.current = null;
      if (pathnameRef.current !== "/login") return;
      nav("/", { replace: true });
    }, 850);
  };

  // Match the vendor launcher: try the saved refresh token before showing a
  // password prompt. A missing or expired token just leaves the form ready.
  // Without internet the saved sign-in is still good, so keep trying: a Mac
  // that just woke up often opens the app before its Wi-Fi is back.
  const [saved, setSaved] = useState<"offline" | "server" | "refused" | null>(null);
  const busyRef = useRef<Busy>("");
  busyRef.current = busy;
  useEffect(() => {
    if (n.demo) return;
    let cancelled = false;
    let timer = 0;
    const again = (ms: number) => {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => void attempt(), ms);
    };
    const attempt = async () => {
      if (busyRef.current !== "") return again(SAVED_RETRY_MS); // the user is signing in
      try {
        await nova.importSaved();
        if (cancelled) return;
        setSaved(null);
        finish("Session restored");
      } catch (e) {
        if (cancelled) return;
        const why = savedSignInProblem(e);
        setSaved(why);
        if (why === "offline" || why === "server") again(SAVED_RETRY_MS);
      }
    };
    again(250);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [n.demo]);

  const signIn = async () => {
    setErr(null);
    if (!n.demo && (!email.trim() || !password)) {
      const missing = email.trim() ? "Enter your password." : "Enter your email address.";
      fail(new Error(missing), missing, "password");
      return;
    }
    setBusy("in");
    try {
      await nova.login(email, password);
      finish("Welcome back");
    } catch (e) {
      setBusy("");
      fail(e, "Antcloud couldn't sign you in. Try again in a minute.", "password");
    }
  };

  const sendReset = async () => {
    setErr(null);
    setForgotSent("");
    if (!emailOk(email)) {
      fail(new Error("Enter a valid email address."), "Enter a valid email address.", "reset");
      return;
    }
    setBusy("forgot");
    try {
      await nova.forgotPassword(email);
      setForgotSent(email);
    } catch (e) {
      fail(e, "Antcloud could not send the reset link. Try again in a minute.", "reset");
    } finally {
      setBusy("");
    }
  };

  const sendOtp = async () => {
    setErr(null);
    setBusy("otp");
    try {
      await nova.sendOtp(phone);
      setOtpSent(true);
      const now = Date.now();
      setOtpWaitUntil(now + OTP_WAIT_MS);
      setOtpNow(now);
    } catch (e) {
      fail(e, "Antcloud could not send the code. Try again in a minute.", "send-code");
    } finally {
      setBusy("");
    }
  };

  const verifyOtp = async () => {
    setErr(null);
    setBusy("otp");
    try {
      await nova.loginWithOtp(phone, otp);
      finish("Welcome back");
    } catch (e) {
      setBusy("");
      fail(e, "Antcloud could not check that code. Try again in a minute.", "check-code");
    }
  };

  const importSession = async () => {
    setErr(null);
    setBusy("import");
    try {
      // Host mode: real stored-token import; the host throws when none exists.
      await nova.importSaved();
      finish("Session restored");
    } catch (e) {
      setBusy("");
      fail(e, "Your saved sign-in could not be used. Sign in here.", "saved");
    }
  };

  const mood: VegaMood = welcome ? "cheer" : err ? "alert" : busy ? "working" : pwFocus ? "shy" : saved ? "working" : "happy";
  const go = (next: Mode) => {
    setMode(next);
    setErr(null);
    setForgotSent("");
    setOtpSent(false);
    setOtp("");
    setOtpWaitUntil(null);
    setOtpNow(Date.now());
  };
  const titleBar = useContext(TitleBarSlot);
  const [title, sub] = welcome
    ? [welcome, "Opening Antcloud."]
    : mode === "forgot"
      ? ["Forgot your password?", "Antcloud emails you a link to set a new one."]
      : mode === "otp"
        ? ["Sign in with a code", "Antcloud sends six digits to your phone."]
        : ["Sign in to Antcloud", "With your Antcloud email and password."];

  return (
    <div className="nova-frame au" data-welcome={welcome ? "" : undefined}>
      {titleBar ? (
        createPortal(
          <header className="scr-top">
            <span className="wordmark">
              <NovaMark size={22} live={false} />
              ANTCLOUD
            </span>
          </header>,
          titleBar,
        )
      ) : (
        <div className="au-brand">
          <NovaMark size={26} live={false} />
          ANTCLOUD
        </div>
      )}

      <main className="au-column">
        <VegaFigure className="au-vega" mood={mood} />
        <section className="au-card" data-shake={shaking || undefined} onAnimationEnd={() => setShaking(false)}>
          <div className="au-words" key={mode}>
            <h1>{title}</h1>
            <p role="status">{sub}</p>
          </div>

          {mode === "forgot" ? (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                if (!welcome) void sendReset();
              }}
            >
              <Field id="au-forgot-email" type="email" label="Email address" value={email} onChange={setEmail} autoComplete="email" autoFocus />
              {forgotSent && (
                <p className="au-note" role="status">
                  Reset link sent to <b>{forgotSent}</b>. Check your inbox.
                </p>
              )}
              <Problem text={err} />
              <Submit ok={!!welcome} busy={busy === "forgot"} label="Send reset link" busyLabel="Sending" />
            </form>
          ) : mode === "in" ? (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                if (!welcome) void signIn();
              }}
            >
              <Field
                id="au-email"
                type="email"
                label="Email address"
                value={email}
                onChange={setEmail}
                inputRef={emailRef}
                autoComplete="email"
              />
              <Field
                id="au-pw"
                type={showPw ? "text" : "password"}
                label="Password"
                value={password}
                onChange={setPassword}
                autoComplete="current-password"
                onFocus={() => setPwFocus(true)}
                onBlur={() => setPwFocus(false)}
                onKey={(e) => setCaps(e.getModifierState?.("CapsLock") ?? false)}
                aside={
                  <button type="button" className="au-link" onClick={() => go("forgot")}>
                    Forgot password?
                  </button>
                }
                trailing={
                  <button
                    type="button"
                    className="au-eye"
                    aria-label={showPw ? "Hide password" : "Show password"}
                    title={showPw ? "Hide password" : "Show password"}
                    onClick={() => setShowPw((v) => !v)}
                  >
                    {showPw ? <EyeOff size={18} strokeWidth={1.8} /> : <Eye size={18} strokeWidth={1.8} />}
                  </button>
                }
              />
              {caps && <p className="au-note">Caps Lock is on.</p>}
              <Problem text={err} />
              <Submit ok={!!welcome} busy={busy === "in"} label="Sign in" busyLabel="Signing in" />
            </form>
          ) : (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                if (otpSent && !welcome) void verifyOtp();
                else if (!welcome) void sendOtp();
              }}
            >
              <Field
                id="au-phone"
                type="tel"
                label="Phone number"
                value={phone}
                onChange={(v) => {
                  setPhone(v);
                  setOtpSent(false);
                  setOtp("");
                  setOtpWaitUntil(null);
                  setOtpNow(Date.now());
                }}
                autoComplete="tel"
                autoFocus
              />
              {otpSent && (
                <Field
                  id="au-otp"
                  type="text"
                  label="One-time code"
                  className="au-code"
                  value={otp}
                  onChange={(v) => setOtp(v.replace(/\D/g, "").slice(0, 6))}
                  autoComplete="one-time-code"
                  numeric
                  autoFocus
                  aside={
                    <button type="button" className="au-link" disabled={busy !== "" || otpWait > 0} onClick={() => void sendOtp()}>
                      Send a new code
                    </button>
                  }
                />
              )}
              <Problem text={err} />
              <Submit
                ok={!!welcome}
                busy={busy === "otp"}
                label={otpSent ? "Verify code" : "Send code"}
                busyLabel={otpSent ? "Verifying" : "Sending"}
              />
            </form>
          )}

          {!err && saved && mode === "in" && (
            <p className="au-note" role="status">
              {saved === "offline"
                ? "No connection yet. You are still signed in, and Antcloud opens by itself once the internet is back."
                : saved === "server"
                  ? "Antcloud's server has a problem. You are still signed in, and Antcloud opens by itself once it answers."
                  : "macOS did not open your saved sign-in. Press Saved sign-in and choose Always Allow, or sign in again."}
            </p>
          )}

          <div className="au-other">
            {mode === "in" ? (
              <>
                <button type="button" className="au-second" onClick={() => go("otp")}>
                  Use a one-time code
                </button>
                {saved && (
                  <button type="button" className="au-second" disabled={busy !== ""} onClick={() => void importSession()}>
                    {busy === "import" ? "Opening…" : "Saved sign-in"}
                  </button>
                )}
              </>
            ) : (
              <button type="button" className="au-second" onClick={() => go("in")}>
                <ArrowLeft size={16} strokeWidth={2} /> Use my email and password instead
              </button>
            )}
          </div>
        </section>
        <p className="au-new">
          New to Antcloud?{" "}
          <button type="button" className="au-link" title="Opens antcloud.co" onClick={() => nova.openSignup()}>
            Create an account
          </button>
        </p>
      </main>

      <p className="au-legal">
        By signing in you agree to Antcloud’s <a href="#/legal?section=terms">Terms and Conditions</a> and{" "}
        <a href="#/legal?section=privacy">Privacy Policy</a>. This app is <a href="#/legal?section=app">independent</a>, not made by
        Antcloud.
      </p>
    </div>
  );
}

function Problem({ text }: { text: string | null }) {
  return text ? (
    <p className="au-err" role="alert">
      <TriangleAlert size={16} strokeWidth={2} />
      {text}
    </p>
  ) : null;
}

function Field({
  id,
  type,
  label,
  value,
  onChange,
  aside,
  trailing,
  className,
  numeric,
  onKey,
  inputRef,
  ...rest
}: {
  id: string;
  type: string;
  label: string;
  value: string;
  onChange: (v: string) => void;
  aside?: React.ReactNode;
  trailing?: React.ReactNode;
  className?: string;
  numeric?: boolean;
  onKey?: (e: React.KeyboardEvent<HTMLInputElement>) => void;
  onFocus?: () => void;
  onBlur?: () => void;
  autoFocus?: boolean;
  inputRef?: React.RefObject<HTMLInputElement | null>;
  autoComplete?: string;
}) {
  return (
    <div className={`au-field${className ? ` ${className}` : ""}`}>
      <div className="au-field-top">
        <label htmlFor={id}>{label}</label>
        {aside}
      </div>
      <div className="au-box">
        <input
          id={id}
          type={type}
          inputMode={numeric ? "numeric" : undefined}
          value={value}
          onChange={(e) => onChange(e.target.value)}
          onKeyDown={onKey}
          ref={inputRef}
          spellCheck={false}
          {...rest}
        />
        {trailing}
      </div>
    </div>
  );
}

function Submit({ ok, busy, label, busyLabel }: { ok: boolean; busy: boolean; label: string; busyLabel: string }) {
  return (
    <button type="submit" className="au-submit" data-ok={ok || undefined} disabled={busy || ok}>
      {ok ? (
        <>
          <Check size={20} strokeWidth={2.6} className="au-check" /> Signed in
        </>
      ) : busy ? (
        <>
          <Loader2 size={18} strokeWidth={2.2} className="au-spin" /> {busyLabel}…
        </>
      ) : (
        label
      )}
    </button>
  );
}
