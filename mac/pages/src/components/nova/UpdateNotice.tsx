"use client";

import { useEffect, useState } from "react";
import { useNavigate } from "react-router-dom";
import { usePlatform } from "@/lib/nova/platform";
import { nova, useNova } from "@/lib/nova/useNova";
import type { UpdateCheckResult } from "@/bridge/types";
import { Btn } from "./ui";
import {
  LOCAL_BASELINE_VERSION,
  LOCAL_CUSTOM_REVISION,
  knownVersion,
  readDismissedUpdate,
  rememberDismissedUpdate,
  updateNoticeKey,
} from "./updateManager";
import "../../styles/update-manager.css";

/**
 * Nonblocking startup update notice. A vendor release above our local baseline
 * is informational only: the update check is not a compatibility test.
 */
export function StartupUpdateNotice() {
  const n = useNova();
  const mac = usePlatform();
  const navigate = useNavigate();
  const [result, setResult] = useState<UpdateCheckResult | null>(null);
  const [dismissed, setDismissed] = useState<string | null>(() => readDismissedUpdate());

  useEffect(() => {
    if (mac) return;
    let alive = true;
    nova
      .checkUpdate()
      .then((checked) => {
        if (alive && checked?.available) setResult(checked);
      })
      .catch(() => {
        /* startup failure stays quiet; manual checks report their own state */
      });
    return () => {
      alive = false;
    };
  }, [mac]);

  if (mac || !result || n.demo || n.flags.updateAvailable || n.client.updating) return null;
  const latest = knownVersion(result.latestVersion);
  const key = updateNoticeKey("host", latest ?? "unknown");
  if (dismissed === key) return null;

  return (
    <div className="banner banner-update update-notice" role="status">
      <span className="banner-title">
        {latest ? `Antcloud ${latest} is out` : "Antcloud released an update"}
      </span>
      <span className="banner-body">
        {`You have your own version (revision ${LOCAL_CUSTOM_REVISION}, built on ${LOCAL_BASELINE_VERSION}). The two have not been tested together.`}
      </span>
      <div className="banner-actions">
        <Btn
          variant="quiet"
          className="btn-sm"
          onClick={() => navigate("/settings", { state: { section: "updates" } })}
        >
          Details
        </Btn>
        <Btn
          variant="ghost"
          className="btn-sm"
          aria-label="Dismiss"
          onClick={() => {
            rememberDismissedUpdate(key);
            setDismissed(key);
          }}
        >
          ×
        </Btn>
      </div>
    </div>
  );
}
