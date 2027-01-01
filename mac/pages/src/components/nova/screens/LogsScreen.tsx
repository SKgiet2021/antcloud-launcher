"use client";

import { fmtRtt } from "@/lib/nova/format";
import { useEffect, useMemo, useState } from "react";
import "../../../styles/screens/pages.css";
import { nova, toast, useNova } from "@/lib/nova/useNova";
import { shortcut, usePlatform } from "@/lib/nova/platform";
import { ScreenShell, Btn, Chip } from "../ui";
import {
  clientLogs,
  diagnosticsLogs,
  doctorOutput,
  redact,
  sessionLogs,
  type LogLevel,
  type LogLine,
} from "@/lib/nova/logs";

type LogTab = "session" | "client" | "diagnostics";

const TABS: ReadonlyArray<{ id: LogTab; label: string }> = [
  { id: "session", label: "Session" },
  { id: "client", label: "Client" },
  { id: "diagnostics", label: "Diagnostics" },
];

interface LogRow {
  t: Date;
  level: LogLevel;
  text: string;
}

const clock = (d: Date) =>
  [d.getHours(), d.getMinutes(), d.getSeconds()]
    .map((x) => String(x).padStart(2, "0"))
    .join(":");

/** Redact every message once; carry the per-tab redaction count along. */
function toRows(lines: LogLine[]): { rows: LogRow[]; count: number } {
  let count = 0;
  const rows = lines.map((l) => {
    const r = redact(l.msg);
    count += r.count;
    return { t: l.t, level: l.level, text: r.text };
  });
  return { rows, count };
}

const stamp = (r: LogRow) => `${clock(r.t)} [${r.level}] ${r.text}`;

/** Offline export: string → Blob → object URL → temporary anchor. */
function downloadText(name: string, mime: string, text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: mime }));
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 0);
}

/** Logs — what the machine said, redacted before it reaches the screen. */
export function LogsScreen() {
  const n = useNova();
  const mac = usePlatform();
  const [tab, setTab] = useState<LogTab>("session");
  const [query, setQuery] = useState("");
  const [openedAt] = useState(() => new Date());

  useEffect(() => {
    if (tab === "diagnostics") void nova.refreshDiagnostics?.();
  }, [tab]);

  const tabLines = useMemo<LogLine[]>(() => {
    /* demo: the mock synthesises its chatter (clearly labelled demo lines).
       host: everything comes from the host via logs.tail / logs.appended /
       diagnostics.get — empty until the host provides lines. */
    if (n.demo) {
      if (tab === "client") return clientLogs(n, mac);
      if (tab === "diagnostics") return diagnosticsLogs(n);
      return sessionLogs(n);
    }
    if (tab === "client") {
      // Only what this client genuinely knows about itself.
      return [
        { t: openedAt, level: "info" as const, msg: `client · nova ${n.client.version}${n.client.hash === "—" ? "" : ` sha=${n.client.hash}`}` },
        { t: openedAt, level: "info" as const, msg: `settings · preset=${n.settings.preset} ${n.settings.resolution}@${n.settings.fps} ${n.settings.codec}` },
        { t: openedAt, level: "info" as const, msg: `clipboard · text sync ${n.settings.clipboardSync ? "on" : "off"} · paste hotkey ${shortcut("Ctrl+F6", mac)}` },
      ];
    }
    if (tab === "diagnostics") return n.diagLogs;
    return n.logs;
  }, [tab, n, openedAt, mac]);

  const { rows, count } = useMemo(() => toRows(tabLines), [tabLines]);

  const shown = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return rows;
    return rows.filter((r) => r.text.toLowerCase().includes(q));
  }, [rows, query]);

  const viewerText = useMemo(() => shown.map(stamp).join("\n"), [shown]);

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(viewerText);
      const count = shown.length;
      toast.ok("Logs copied", `${count} log ${count === 1 ? "line" : "lines"} copied to the clipboard.`);
    } catch {
      toast.error("Copy failed", "The clipboard is unavailable.");
    }
  };
  const exportLog = () => downloadText(`antcloud-${tab}.log`, "text/plain", viewerText);

  return (
    <ScreenShell>
      <div className="page-body nova-scroll">
        <div className="page-head">
          <h1 className="page-title">Logs</h1>
          <div className="page-actions">
            {count > 0 && <Chip tone="outline">{count} private {count === 1 ? "value" : "values"} hidden</Chip>}
            <Btn variant="quiet" className="btn-sm" disabled={shown.length === 0} onClick={() => void copy()}>
              Copy
            </Btn>
            <Btn
              variant="quiet"
              className="btn-sm"
              disabled={shown.length === 0}
              onClick={exportLog}
            >
              Save as file
            </Btn>
          </div>
        </div>

        <div className="page-tabs auth-tabs" role="tablist" aria-label="Log source">
          {TABS.map((t) => (
            <button
              key={t.id}
              type="button"
              role="tab"
              aria-selected={tab === t.id}
              className="page-tab auth-tab"
              data-on={tab === t.id || undefined}
              onClick={() => setTab(t.id)}
            >
              {t.label}
            </button>
          ))}
        </div>

        <div className="log-toolbar">
          <input
            className="inp log-search"
            type="text"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Search the log"
            aria-label="Search the log"
          />
          <span className="log-count">
            {shown.length} of {rows.length} {rows.length === 1 ? "line" : "lines"}
          </span>
        </div>

        <div className="log-view nova-scroll" aria-label={`${tab} log`}>
          {shown.length === 0 ? (
            <p className="log-empty">
              {rows.length === 0 && !n.demo
                ? "Nothing logged yet."
                : "No line matches your search."}
            </p>
          ) : (
            shown.map((r, i) => (
              <div
                className="log-line"
                data-level={r.level}
                key={`${r.t.getTime()}-${r.level}-${i}`}
              >
                <span className="log-time">{clock(r.t)}</span>
                <span
                  className={`log-dot${r.level === "warn" ? " log-dot-warn" : r.level === "error" ? " log-dot-error" : ""}`}
                  aria-hidden="true"
                />
                <span className="log-msg">{r.text}</span>
              </div>
            ))
          )}
        </div>

        {tab === "diagnostics" && (
          <>
            {n.demo && <pre className="log-pre">{doctorOutput(n)}</pre>}
            <div className="log-spec">
              <div className="log-spec-row">
                <span className="lab">Stream window file</span>
                <span className="mono">{n.client.path}</span>
              </div>
              <div className="log-spec-row">
                <span className="lab">Version</span>
                <span className="mono">v{n.client.version}</span>
              </div>
              <div className="log-spec-row">
                <span className="lab">Fingerprint</span>
                <span className="mono">{n.client.hash}</span>
              </div>
              {n.demo && (
                <div className="log-spec-row">
                  <span className="lab">Tunnel</span>
                  <span className="mono">connected, udp 47998–48000</span>
                </div>
              )}
              <div className="log-spec-row">
                <span className="lab">Region</span>
                <span className="mono">{n.machine.region}</span>
              </div>
              <div className="log-spec-row">
                <span className="lab">Delay</span>
                <span className="mono">{fmtRtt(n.machine.rttMs)}</span>
              </div>
            </div>
          </>
        )}
      </div>
    </ScreenShell>
  );
}
