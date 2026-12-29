"use client";

import { Link } from "react-router-dom";
import type { FileSendItem } from "@/bridge/types";
import { useFiles } from "@/lib/nova/useFiles";
import { Btn } from "./ui";
import { FILE_TRAY_TITLE, fileErrorText, HELPER_OLD_FILES } from "./filesCopy";
import "../../styles/screens/files.css";

function percentOf(item: FileSendItem): number {
  if (item.state === "done") return 100;
  if (item.totalBytes <= 0) return 0;
  return Math.min(100, Math.max(0, Math.round((item.sentBytes * 100) / item.totalBytes)));
}

/** Sending and sent files, with a Cancel button for those still on their way. */
export function FileTray({ className }: { className?: string }) {
  const { status, cancel } = useFiles();
  if (!status) return null;
  const items = status.items;
  const helperOld = status.helper === "old";
  if (items.length === 0 && !helperOld) return null;

  return (
    <section className={`files-tray ${className ?? ""}`} aria-label={FILE_TRAY_TITLE}>
      <h2 className="files-title">{FILE_TRAY_TITLE}</h2>
      {items.length > 0 && (
        <ul className="files-list" aria-live="polite">
          {items.map((item) => {
            const sending = item.state === "sending";
            const waiting = item.state === "queued";
            const percent = percentOf(item);
            return (
              <li key={item.id} className="files-row" data-state={item.state}>
                <div className="files-row-txt">
                  <b className="files-name">{item.name}</b>
                  {waiting && <span className="files-line">Waiting</span>}
                  {sending && (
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
                {(sending || waiting) && (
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
