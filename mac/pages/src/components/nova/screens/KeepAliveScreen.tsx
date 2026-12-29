"use client";

import { useState } from "react";
import { Link } from "react-router-dom";
import "../../../styles/screens/flow.css";
import { nova, useNova } from "@/lib/nova/useNova";
import { requestStop } from "@/lib/nova/sessionActions";
import { ScreenShell, Btn } from "../ui";
import { TimeOdometer } from "../Odometer";
import { SecondDisplayPilot } from "../SecondDisplayPilot";
import { HoldTimer } from "../HoldTimer";
import { DownloadGuard } from "../DownloadGuard";
import { FileTray } from "../FileTray";
import { LeaveDialog } from "../LeaveDialog";
import { fmtClock, fmtDur, resetText, streamLine } from "@/lib/nova/format";
import { usePlatform } from "@/lib/nova/platform";
import { streamFailureText } from "@/lib/nova/streamFailure";

/** Keep-alive — the pilot light, enlarged. The PC keeps running; data and plan time are used. */
export function KeepAliveScreen() {
  const n = useNova();
  const mac = usePlatform();
  const [connecting, setConnecting] = useState(false);
  const nobodyYet = n.snapshot.holdHasNoStream === true;
  const failure = streamFailureText(n.snapshot.streamFailure, mac);

  const connect = async () => {
    if (connecting) return;
    setConnecting(true);
    try {
      await nova.connect(n.settings);
    } catch {
      // The host surfaces the failure through the session state/error screen.
    } finally {
      setConnecting(false);
    }
  };

  return (
    <ScreenShell footer={false}>
      <div className="boot-wrap">
        <div className="ready-col nova-rise">
          <div className="ka-pilot" aria-hidden="true">
            <span />
          </div>

          <h1 className="flow-title">{nobodyYet ? "Your PC is on" : "Your PC is staying on"}</h1>
          <p className="flow-sub">
            {nobodyYet ? "It is ready for you." : "The stream is hidden, not closed."}{" "}
            {nobodyYet || n.snapshot.holdIsSmall
              ? "It uses plan time, but hardly any data."
              : "It uses plan time and as much data as a visible stream."}{" "}
            Keep this app open
            {mac ? ", and the lid too: a closed MacBook sleeps, and your PC then turns itself off." : "."}
          </p>

          {n.snapshot.holdAtRisk && (
            <div className="ka-risk" role="alert">
              <div>
                <p className="ka-risk-title">The stream dropped</p>
                <p className="ka-risk-body">
                  {failure ? `${failure} ` : ""}The app is reconnecting. Without it your PC may shut down within about a minute.
                </p>
              </div>
              <Btn
                variant="primary"
                className="btn-sm"
                disabled={connecting}
                aria-busy={connecting}
                onClick={() => void connect()}
              >
                {connecting ? "Connecting…" : "Connect now"}
              </Btn>
            </div>
          )}

          {!n.snapshot.holdAtRisk && failure && (
            <div className="ka-risk ka-risk-over" role="status">
              <div>
                <p className="ka-risk-title">The last stream dropped</p>
                <p className="ka-risk-body">{failure}</p>
              </div>
            </div>
          )}

          <div className="ka-stats">
            <div className="ka-stat">
              <b>{fmtClock(n.idleSec)}</b>
              <span className="lab">{nobodyYet ? "since it was ready" : "you've been away"}</span>
            </div>
            <div className="ka-stat">
              <b>
                <TimeOdometer minutes={Math.ceil(n.remaining - 1e-6)} />
              </b>
              <span className="lab">plan time left{resetText(n.resetAt, ", resets ")}</span>
            </div>
            {n.heldSec - n.idleSec >= 60 && (
              <div className="ka-stat">
                <b>{fmtDur(n.heldSec / 60)}</b>
                <span className="lab">kept on this session</span>
              </div>
            )}
          </div>

          <div className="ready-actions">
            <Btn
              variant="primary"
              className="btn-lg"
              disabled={connecting}
              aria-busy={connecting}
              onClick={() => void connect()}
            >
              {connecting ? "Connecting…" : "Connect"}
            </Btn>
            <Btn variant="warn" className="btn-lg" onClick={() => void requestStop()}>
              Stop PC
            </Btn>
          </div>

          <p className="ka-picture">
            {streamLine(n.settings)}
            <Link to="/stream-settings">Change</Link>
          </p>

          <HoldTimer />

          <DownloadGuard />
          <FileTray />

          <SecondDisplayPilot enabled />
        </div>
      </div>
      {n.snapshot.leavePrompt && <LeaveDialog />}
    </ScreenShell>
  );
}
