"use client";

import { Link } from "react-router-dom";
import type { FileReceiveItem, FileSendItem } from "@/bridge/types";
import { useFiles } from "@/lib/nova/useFiles";
import { useFromPc } from "@/lib/nova/useFromPc";
import { Btn } from "./ui";
import {
  HELPER_OLD_FILES,
  ON_YOUR_MAC,
  SHOW_IN_FINDER,
  TRY_AGAIN,
  fileErrorText,
  fileReceiveErrorText,
  fileTrayTitle,
} from "./filesCopy";
import "../../styles/screens/files.css";

function percentOf(item: FileSendItem): number {
  if (item.state === "done") return 100;
  if (item.totalBytes <= 0) return 0;
  return Math.min(100, Math.max(0, Math.round((item.sentBytes * 100) / item.totalBytes)));
}

function receivePercentOf(item: FileReceiveItem): number {
  if (item.state === "done") return 100;
  if (item.totalBytes <= 0) return 0;
  return Math.min(100, Math.max(0, Math.round((item.receivedBytes * 100) / item.totalBytes)));
}

/** Files going both ways in one calm tray: up to the PC, down from the PC. */
export function FileTray({ className }: { className?: string }) {
  const { status, cancel } = useFiles();
  const fromPc = useFromPc();
  const sent = status?.items ?? [];
  const received = fromPc.status?.items ?? [];
  const helperOld = status?.helper === "old";
  const sending = sent.length > 0 || helperOld;
  // An old helper is only mentioned in Settings: nobody asked for a file here.
  const receiving = received.length > 0;
  if (!sending && !receiving) return null;
  const title = fileTrayTitle(sending, receiving);

  return (
    <section className={`files-tray ${className ?? ""}`} aria-label={title}>
      <h2 className="files-title">{title}</h2>
      {(sent.length > 0 || received.length > 0) && (
        <ul className="files-list" aria-live="polite">
          {sent.map((item) => {
            const isSending = item.state === "sending";
            const waiting = item.state === "queued";
            const percent = percentOf(item);
            return (
              <li key={`send-${item.id}`} className="files-row" data-state={item.state} data-dir="to-pc">
                <div className="files-row-main">
                  <span className="files-arrow" aria-hidden="true">↑</span>
                  <div className="files-row-txt">
                    <b className="files-name">{item.name}</b>
                    {waiting && <span className="files-line">Waiting</span>}
                    {isSending && (
                      <>
                        <div
                          className="files-bar"
                          role="progressbar"
                          aria-label={`Sending ${item.name}`}
                          aria-valuemin={0}
                          aria-valuemax={100}
                          aria-valuenow={percent}
                        >
                          <span style={{ width: `${percent}%` }} />
                        </div>
                        <span className="files-line">{percent}%</span>
                      </>
                    )}
                    {item.state === "done" && (
                      <span className="files-line">
                        {item.savedName && item.savedName !== item.name
                          ? `Saved as ${item.savedName} in Downloads\\From Mac`
                          : "Sent to Downloads\\From Mac"}
                      </span>
                    )}
                    {item.state === "cancelled" && <span className="files-line">Cancelled.</span>}
                    {item.state === "failed" && (
                      <span className="files-line">{fileErrorText(item.error)}</span>
                    )}
                  </div>
                </div>
                {(isSending || waiting) && (
                  <Btn
                    variant="ghost"
                    className="btn-sm"
                    aria-label={`Cancel sending ${item.name}`}
                    onClick={() => void cancel(item.id)}
                  >
                    Cancel
                  </Btn>
                )}
              </li>
            );
          })}
          {received.map((item) => {
            const isReceiving = item.state === "receiving";
            const waiting = item.state === "queued";
            // A file with the original name may already be in Downloads.
            const name = item.state === "done" && item.savedName ? item.savedName : item.name;
            const percent = receivePercentOf(item);
            return (
              <li key={`receive-${item.id}`} className="files-row" data-state={item.state} data-dir="from-pc">
                <div className="files-row-main">
                  <span className="files-arrow" aria-hidden="true">↓</span>
                  <div className="files-row-txt">
                    <b className="files-name">{name}</b>
                    {waiting && <span className="files-line">Waiting</span>}
                    {isReceiving && (
                      <>
                        <div
                          className="files-bar"
                          role="progressbar"
                          aria-label={`Receiving ${item.name}`}
                          aria-valuemin={0}
                          aria-valuemax={100}
                          aria-valuenow={percent}
                        >
                          <span style={{ width: `${percent}%` }} />
                        </div>
                        <span className="files-line">{percent}%</span>
                      </>
                    )}
                    {item.state === "done" && <span className="files-line">{ON_YOUR_MAC}</span>}
                    {item.state === "cancelled" && <span className="files-line">Cancelled.</span>}
                    {item.state === "failed" && (
                      <span className="files-line">{fileReceiveErrorText(item.error)}</span>
                    )}
                  </div>
                </div>
                {(isReceiving || waiting) && (
                  <Btn
                    variant="ghost"
                    className="btn-sm"
                    aria-label={`Cancel receiving ${item.name}`}
                    onClick={() => void fromPc.cancel(item.id)}
                  >
                    Cancel
                  </Btn>
                )}
                {item.state === "done" && (
                  <Btn
                    variant="ghost"
                    className="btn-sm"
                    aria-label={`Show ${name} in Finder`}
                    onClick={() => void fromPc.show(item.id)}
                  >
                    {SHOW_IN_FINDER}
                  </Btn>
                )}
                {item.state === "failed" && (
                  <Btn
                    variant="ghost"
                    className="btn-sm"
                    aria-label={`Try again receiving ${item.name}`}
                    onClick={() => void fromPc.retry(item.id)}
                  >
                    {TRY_AGAIN}
                  </Btn>
                )}
              </li>
            );
          })}
        </ul>
      )}
      {helperOld && (
        <p className="files-note">
          {HELPER_OLD_FILES}{" "}
          <Link to="/settings" state={{ section: "helper" }}>
            PC helper settings
          </Link>
        </p>
      )}
    </section>
  );
}
