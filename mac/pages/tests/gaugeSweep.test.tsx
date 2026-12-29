import { afterEach, expect, it } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { useGaugeSweep } from "@/lib/nova/useGaugeSweep";

let root: Root | null = null;
let container: HTMLDivElement | null = null;

afterEach(() => {
  act(() => root?.unmount());
  container?.remove();
  root = container = null;
  document.getElementById("nova-reduce-motion")?.remove();
});

/** What the dial shows shortly after Home opened with 100 minutes left. */
async function shortlyAfterOpening(): Promise<{ value: number; sweeping: boolean }> {
  let seen = { value: 0, sweeping: true };
  function Dial() {
    seen = useGaugeSweep(100);
    return null;
  }
  container = document.createElement("div");
  document.body.append(container);
  root = createRoot(container);
  await act(async () => root!.render(<Dial />));
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 120));
  });
  return seen;
}

it("the dial fills up when Home opens", async () => {
  const seen = await shortlyAfterOpening();
  expect(seen.sweeping).toBe(true);
  expect(seen.value).toBeLessThan(100);
});

it("\"Less motion\" in the settings shows the time at once", async () => {
  // What GlobalLayer adds while the setting is on.
  const style = document.createElement("style");
  style.id = "nova-reduce-motion";
  document.head.append(style);
  expect(await shortlyAfterOpening()).toEqual({ value: 100, sweeping: false });
});
