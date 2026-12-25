import { MockSessionController } from "./mockController";
import { HostSessionController, type NovaController } from "@/bridge/hostSessionController";
import { MockHostBridge } from "@/bridge/mockHostBridge";
import { isNovaBridge, type NovaBridge } from "@/bridge/types";

/**
 * Controller selection.
 *
 * • `window.nova` present (WebView2 shell injected it) → HostSessionController
 *   over the real host bridge. Production mode: real copy, real actions,
 *   honest "Unknown"/empty states for anything the host doesn't provide.
 * • no `window.nova`, no query flag → MockSessionController directly — the
 *   browser preview / demo build.
 * • `?bridge=mock` → MockSessionController wrapped in the MockHostBridge and
 *   HostSessionController, exercising the full bridge path without Windows.
 * • `?bridge=host` → require the host; hard failure when `window.nova` is
 *   missing (never silently fall back to the demo).
 */
export type { NovaController };
export { MockSessionController, HostSessionController, MockHostBridge };
export type { NovaBridge } from "@/bridge/types";

export function createSessionController(): NovaController {
  const w = window as unknown as { nova?: unknown };
  const forced = new URLSearchParams(window.location.search).get("bridge");
  const hostBridge: NovaBridge | null = isNovaBridge(w.nova) ? w.nova : null;

  if (forced === "host") {
    if (!hostBridge)
      throw new Error("Antcloud requires the host bridge (?bridge=host) but window.nova is missing.");
    return new HostSessionController(hostBridge);
  }

  if (forced === "mock") {
    const mock = new MockSessionController();
    return new HostSessionController(new MockHostBridge(mock), { demo: true });
  }

  if (hostBridge) return new HostSessionController(hostBridge);

  // No host bridge — the mock is the product for this build.
  return new MockSessionController();
}
