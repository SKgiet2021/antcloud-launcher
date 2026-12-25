import { act, useEffect } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

beforeEach(() => {
  vi.resetModules();
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
});
afterEach(() => vi.restoreAllMocks());

it("says offline straight away when the app opens without internet", async () => {
  const onLine = vi.spyOn(navigator, "onLine", "get").mockReturnValue(false);
  const { bindConnectivity, useConnectivity } = await import("@/lib/nova/connectivity");
  function Page() {
    const online = useConnectivity();
    useEffect(() => bindConnectivity(), []);
    return <p>{online ? "online" : "offline"}</p>;
  }
  const box = document.createElement("div");
  const root = createRoot(box);
  act(() => root.render(<Page />));
  expect(box.textContent).toBe("offline");
  onLine.mockReturnValue(true);
  act(() => void window.dispatchEvent(new Event("online")));
  expect(box.textContent).toBe("online");
  act(() => root.unmount());
});
