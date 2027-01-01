"use client";

import { useMemo, useState } from "react";
import { Link } from "react-router-dom";
import "../../../styles/screens/flow.css";
import "../../../styles/screens/pages.css";
import { useNova } from "@/lib/nova/useNova";
import { ScreenShell, Btn } from "../ui";
import { codecLabel, endedLabel, fmtBytes, fmtDur, fmtFull, fmtInt, resetText, streamLine } from "@/lib/nova/format";
import { ERRORS } from "@/lib/nova/errors";
import { mapHostError } from "@/lib/nova/errorMap";
import { deviceName, usePlatform } from "@/lib/nova/platform";
import type { SessionRecord } from "@/lib/nova/types";

type HistoryFilter = "all" | "stream" | "keep" | "problems";

const FILTERS: ReadonlyArray<{ id: HistoryFilter; label: string }> = [
  { id: "all", label: "All" },
  { id: "stream", label: "Streamed only" },
  { id: "keep", label: "Kept on" },
  { id: "problems", label: "Problems" },
];

const DAYS = 14;
const CHART_W = 1312; // 1440 artboard minus the 64px insets
const CHART_H = 132;
const BASELINE = 106;
const PLOT_H = 84;
const BAR_W = 22;
const WEEKDAY = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

function matchesFilter(r: SessionRecord, f: HistoryFilter): boolean {
  if (f === "stream") return r.held === 0 && r.ended !== "kept";
  if (f === "keep") return r.held > 0 || r.ended === "kept";
  if (f === "problems") return r.ended === "error" || r.ended === "plan" || r.ended === "reset" || r.ended === "lost";
  return true;
}

interface DayBucket {
  date: Date;
  minutes: number;
  held: number;
}

const dayKey = (d: Date) => `${d.getFullYear()}-${d.getMonth()}-${d.getDate()}`;

/** Sum minutes by local day for the last 14 days, today included. */
export function buildDays(all: SessionRecord[], now: Date): DayBucket[] {
  const y = now.getFullYear();
  const m = now.getMonth();
  const d = now.getDate();
  const days: DayBucket[] = [];
  for (let i = DAYS - 1; i >= 0; i--) {
    days.push({ date: new Date(y, m, d - i), minutes: 0, held: 0 });
  }
  const byDay = new Map(days.map((b, i) => [dayKey(b.date), i]));
  const windowStart = days[0].date.getTime();
  const nowMs = now.getTime();

  // Splits [from, to) at local midnights and gives each day its exact share of `total`.
  const spread = (from: number, to: number, total: number, field: "minutes" | "held") => {
    if (to <= from || total <= 0) return;
    const pieces: Array<{ i: number; ms: number }> = [];
    let t = from;
    while (t < to) {
      const cur = new Date(t);
      // Local midnight, so 23- and 25-hour days split where the clock says.
      const next = new Date(cur.getFullYear(), cur.getMonth(), cur.getDate() + 1).getTime();
      const end = Math.min(to, next);
      const i = byDay.get(dayKey(cur));
      if (i !== undefined) pieces.push({ i, ms: end - t });
      t = end;
    }
    let left = total;
    for (let k = 0; k < pieces.length; k++) {
      const part = k === pieces.length - 1 ? left : (pieces[k].ms / (to - from)) * total;
      days[pieces[k].i][field] += part;
      left -= part;
    }
  };

  for (const r of all) {
    const start = r.start.getTime();
    const end = start + r.minutes * 60_000;
    const clippedEnd = Math.min(end, nowMs);
    if (clippedEnd <= windowStart || start >= nowMs) continue;
    const from = Math.max(start, windowStart);
    const totalMs = clippedEnd - from;
    // Full sessions keep their stored minute counts exactly; clipped ones scale.
    const minutes = from === start && clippedEnd === end ? r.minutes : (r.minutes * totalMs) / Math.max(1, end - start);
    spread(from, clippedEnd, minutes, "minutes");

    const held = Math.min(r.held, r.minutes);
    if (held <= 0) continue;
    const spans = (r.heldSpans ?? [])
      .map((span) => ({ from: Math.max(start, Date.parse(span.start)), to: Math.min(end, Date.parse(span.end)) }))
      .filter((span) => span.to > span.from);
    const heldMs = spans.reduce((sum, span) => sum + (span.to - span.from), 0);
    if (!heldMs) {
      // Older records only have the total. Give each day the same fraction.
      spread(from, clippedEnd, minutes * held / r.minutes, "held");
      continue;
    }
    for (const span of spans) {
      const a = Math.max(from, span.from);
      const b = Math.min(clippedEnd, span.to);
      spread(a, b, held * (b - a) / heldMs, "held");
    }
  }
  return days;
}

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

const totalBytes = (r: SessionRecord) => (r.bytesDown ?? 0) + (r.bytesUp ?? 0);

/** What the stream was set to, and the finer details under it. */
function pictureLines(r: SessionRecord): { main: string; more: string } | null {
  const s = r.settings;
  if (!s?.resolution || !s.fps || !s.bitrateKbps) return null;
  const more = [
    s.codec ? codecLabel(s.codec) : null,
    s.hdr ? "HDR" : null,
    s.yuv444 ? "4:4:4 colour" : null,
    s.packetSize ? `${s.packetSize}-byte packets` : null,
  ].filter(Boolean);
  return {
    main: streamLine({ resolution: s.resolution, fps: s.fps, bitrateKbps: s.bitrateKbps }),
    more: more.join(", "),
  };
}

const csvCell = (v: string) => (/[",\n]/.test(v) ? `"${v.replace(/"/g, '""')}"` : v);

function buildCsv(rows: SessionRecord[]): string {
  const lines = [
    "start,duration_min,kept_min,ended,kind,bytes_down,bytes_up,bytes_total,avg_ping_ms,error,resolution,fps,bitrate_kbps,codec,packet_size,yuv444,hdr",
  ];
  for (const r of rows) {
    lines.push(
      [
        r.start.toISOString(),
        String(r.minutes),
        String(r.held),
        r.ended,
        r.kind,
        // Left empty when nothing was measured: a zero would read as "no data used".
        String(r.bytesDown || ""),
        String(r.bytesUp || ""),
        String(totalBytes(r) || ""),
        r.avgPingMs ? String(r.avgPingMs) : "",
        r.error ?? "",
        ...[
          r.settings?.resolution,
          r.settings?.fps,
          r.settings?.bitrateKbps,
          r.settings?.codec,
          r.settings?.packetSize,
          r.settings?.yuv444,
          r.settings?.hdr,
        ].map((v) => String(v ?? "")),
      ]
        .map(csvCell)
        .join(","),
    );
  }
  return lines.join("\n");
}

/** Time per day: mint for streaming, amber at the base for the part the PC was only kept on. */
function UsageChart({ days, max }: { days: DayBucket[]; max: number }) {
  const pad = 8;
  const slot = (CHART_W - 2 * pad) / days.length;
  return (
    <svg
      className="chart-svg"
      viewBox={`0 0 ${CHART_W} ${CHART_H}`}
      width="100%"
      height={CHART_H}
      role="img"
      aria-label="Time used per day over the last 14 days"
    >
      <line x1={0} y1={BASELINE + 0.5} x2={CHART_W} y2={BASELINE + 0.5} stroke="var(--rule-faint)" strokeWidth={1} />
      {days.map((d, i) => {
        const cx = pad + slot * i + slot / 2;
        const total = d.minutes > 0 ? Math.max(2, (d.minutes / max) * PLOT_H) : 0;
        const held = d.held > 0 ? Math.min(total, Math.max(2, (d.held / max) * PLOT_H)) : 0;
        const mintH = Math.max(0, total - held);
        return (
          <g key={d.date.getTime()}>
            <title>
              {WEEKDAY[d.date.getDay()]} {d.date.getDate()}: {d.minutes > 0 ? fmtDur(d.minutes) : "not used"}
              {d.held > 0 ? `, ${fmtDur(d.held)} of it kept on` : ""}
            </title>
            {/* The whole column answers the pointer, not only the bar. */}
            <rect x={pad + slot * i} y={0} width={slot} height={CHART_H} fill="transparent" />
            {mintH > 0 && (
              <rect x={cx - BAR_W / 2} y={BASELINE - total} width={BAR_W} height={mintH} rx={3} fill="var(--mint)" />
            )}
            {held > 0 && (
              <rect x={cx - BAR_W / 2} y={BASELINE - held} width={BAR_W} height={held} rx={3} fill="var(--amber-deep)" />
            )}
            {d.minutes > 0 && (
              <text className="chart-val" x={cx} y={BASELINE - total - 7} textAnchor="middle">
                {fmtDur(d.minutes)}
              </text>
            )}
            <text className="chart-day" x={cx} y={CHART_H - 4} textAnchor="middle">
              {i === days.length - 1 ? "Today" : `${WEEKDAY[d.date.getDay()]} ${d.date.getDate()}`}
            </text>
          </g>
        );
      })}
    </svg>
  );
}

/** History — every session with the time and the data it used. */
export function HistoryScreen() {
  const n = useNova();
  const mac = usePlatform();
  const device = deviceName(mac);
  const [filter, setFilter] = useState<HistoryFilter>("all");

  const all = useMemo(
    () => [...n.recent, ...n.archive].sort((a, b) => b.start.getTime() - a.start.getTime()),
    [n.recent, n.archive],
  );
  const rows = useMemo(() => all.filter((r) => matchesFilter(r, filter)), [all, filter]);
  const totals = useMemo(() => {
    let down = 0;
    let up = 0;
    let minutes = 0;
    let held = 0;
    let problems = 0;
    let measured = 0;
    for (const r of all) {
      down += r.bytesDown ?? 0;
      up += r.bytesUp ?? 0;
      minutes += r.minutes;
      held += r.held;
      if (matchesFilter(r, "problems")) problems += 1;
      if (totalBytes(r) > 0) measured += 1;
    }
    return { down, up, minutes, held, problems, measured };
  }, [all]);
  const days = useMemo(() => buildDays(all, n.now), [all, n.now]);
  const max = useMemo(() => Math.max(1, ...days.map((d) => d.minutes)), [days]);

  const exportCsv = () => downloadText("antcloud-history.csv", "text/csv", buildCsv(rows));
  const exportJson = () =>
    downloadText(
      "antcloud-history.json",
      "application/json",
      JSON.stringify(
        rows.map((r) => ({
          id: r.id,
          start: r.start.toISOString(),
          minutes: r.minutes,
          held: r.held,
          ended: r.ended,
          kind: r.kind,
          bytesDown: r.bytesDown || null,
          bytesUp: r.bytesUp || null,
          avgPingMs: r.avgPingMs ?? null,
          error: r.error ?? null,
          settings: r.settings ?? null,
        })),
        null,
        2,
      ),
    );

  if (all.length === 0) {
    return (
      <ScreenShell>
        <div className="flow-center">
          <div className="hist-empty nova-rise">
            <h1 className="flow-title">No sessions yet</h1>
            <p className="flow-sub">
              Every time you use your cloud PC it shows up here, with the time and the data it used.
            </p>
            <Link to="/" className="btn btn-primary">
              Go home
            </Link>
          </div>
        </div>
      </ScreenShell>
    );
  }

  return (
    <ScreenShell>
      <div className="page-body nova-scroll">
        <div className="page-head">
          <h1 className="page-title">History</h1>
          <div className="page-actions">
            <Btn variant="quiet" className="btn-sm" onClick={exportCsv}>
              Export CSV
            </Btn>
            <Btn variant="quiet" className="btn-sm" onClick={exportJson}>
              Export JSON
            </Btn>
          </div>
        </div>

        <dl className="totals">
          <div>
            <dt>Time used</dt>
            <dd>{fmtDur(totals.minutes)}</dd>
            {totals.held > 0 && <dd className="totals-sub">{fmtDur(totals.held)} of it kept on</dd>}
          </div>
          <div>
            <dt>Data used</dt>
            <dd>{fmtBytes(totals.down + totals.up)}</dd>
            {totals.down + totals.up > 0 && (
              <dd className="totals-sub">
                {fmtBytes(totals.down)} down, {fmtBytes(totals.up)} up
              </dd>
            )}
            {/* Older sessions were not measured; without this the total would pass for all of them. */}
            {totals.measured > 0 && totals.measured < all.length && (
              <dd className="totals-sub">
                measured in {fmtInt(totals.measured)} of {fmtInt(all.length)} sessions
              </dd>
            )}
          </div>
          <div>
            <dt>Sessions</dt>
            <dd>{fmtInt(all.length)}</dd>
          </div>
          <div>
            <dt>With problems</dt>
            <dd>{fmtInt(totals.problems)}</dd>
          </div>
        </dl>

        <div className="chart-wrap">
          <div className="chart-legend">
            <span className="chart-title">Last 14 days</span>
            <span className="chart-swatch chart-swatch-mint" aria-hidden="true" />
            Streaming
            <span className="chart-swatch chart-swatch-amber" aria-hidden="true" />
            Kept on while hidden
          </div>
          <UsageChart days={days} max={max} />
        </div>

        <div className="page-tabs auth-tabs" role="tablist" aria-label="Session filter">
          {FILTERS.map((f) => (
            <button
              key={f.id}
              type="button"
              role="tab"
              aria-selected={filter === f.id}
              className="page-tab auth-tab"
              data-on={filter === f.id || undefined}
              onClick={() => setFilter(f.id)}
            >
              {f.label}
            </button>
          ))}
        </div>

        {rows.length === 0 ? (
          <p className="page-empty">No sessions of this kind.</p>
        ) : (
          <table className="tbl hist-tbl">
            <thead>
              <tr>
                <th>Started</th>
                <th>Time used</th>
                <th>Kept on</th>
                <th>Picture</th>
                <th>Data used</th>
                <th>Average delay</th>
                <th>How it ended</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => {
                const picture = pictureLines(r);
                return (
                  <tr key={r.id}>
                    <td>{fmtFull(r.start)}</td>
                    <td className="hist-strong">{fmtDur(r.minutes)}</td>
                    <td>{r.held > 0 ? fmtDur(r.held) : "—"}</td>
                    <td>
                      {picture?.main ?? "—"}
                      {picture?.more && <span className="hist-more">{picture.more}</span>}
                    </td>
                    <td className="hist-strong">
                      {fmtBytes(totalBytes(r))}
                      {totalBytes(r) > 0 && (
                        <span className="hist-more">
                          {fmtBytes(r.bytesDown)} down, {fmtBytes(r.bytesUp)} up
                        </span>
                      )}
                    </td>
                    <td>{r.avgPingMs ? `${Math.round(r.avgPingMs)} ms` : "—"}</td>
                    <td>
                      {endedLabel(r)}
                      {r.error && (
                        <span className="hist-err" title={r.error}>
                          {ERRORS[mapHostError(r.error)].title}
                        </span>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}

        <p className="page-foot">
          Kept on is the time your PC stayed on with the stream hidden. It counts toward your
          plan{resetText(n.resetAt, ", which resets ")}. Data is everything {device} sent and received on the
          stream&apos;s connection during a session, so other downloads on that connection count too.
        </p>
      </div>
    </ScreenShell>
  );
}
