import { describe, expect, it } from "vitest";
import { mapHostError } from "@/lib/nova/errorMap";
import { ERRORS, ERROR_NOTES, ERROR_ORDER } from "@/lib/nova/errors";
import { HOTKEYS } from "@/lib/nova/types";

describe("mapHostError", () => {
  it("maps every documented backend code to a UI reason", () => {
    const table: Array<[string, string]> = [
      ["daytime", "daytime"],
      ["vmissue", "vmissue"],
      ["dual", "dual"],
      ["planover", "planover"],
      ["serversfull", "serversfull"],
      ["wrongToken", "wrongToken"],
      ["videonotstarting", "videonotstarting"],
      ["vmnotfound", "vmnotfound"],
      ["accountDisabled", "accountDisabled"],
      ["maintenancefull", "maintenanceFull"],
      ["maintenancepartial", "maintenancePartial"],
      ["clientMissing", "clientMissing"],
      ["vpnMissing", "vpnMissing"],
      ["compatibility", "compatibility"],
      ["offline", "offline"],
      ["settingsNotSaved", "settingsNotSaved"],
      ["notRunning", "notRunning"],
    ];
    for (const [raw, want] of table) expect(mapHostError(raw)).toBe(want);
  });

  it("is case-insensitive and trims", () => {
    expect(mapHostError("  ServersFull ")).toBe("serversfull");
    expect(mapHostError("VMNOTFOUND")).toBe("vmnotfound");
  });

  it("maps aliases the backend uses", () => {
    expect(mapHostError("capacity")).toBe("serversfull");
    expect(mapHostError("authInvalid")).toBe("wrongToken");
    expect(mapHostError("suspended")).toBe("accountDisabled");
    expect(mapHostError("versionMismatch")).toBe("compatibility");
    expect(mapHostError("tunnelmissing")).toBe("vpnMissing");
    expect(mapHostError("planRequired")).toBe("planRequired");
    expect(mapHostError("inactive: unknown")).toBe("vmissue");
    expect(mapHostError("socket disconnected: unknown")).toBe("offline");
    expect(mapHostError("settingsNotApplied")).toBe("settingsNotSaved");
    expect(mapHostError("not running")).toBe("notRunning");
    expect(mapHostError("sessionNotRunning")).toBe("notRunning");
  });

  it("never throws and falls back to unknown", () => {
    expect(mapHostError("absolutely-novel-code")).toBe("unknown");
    expect(mapHostError("")).toBe("unknown");
    expect(mapHostError(null)).toBe("unknown");
    expect(mapHostError(undefined)).toBe("unknown");
    expect(mapHostError(42)).toBe("unknown");
  });
});

describe("error copy", () => {
  it("describes the dual error as another device using your PC", () => {
    expect(ERRORS.dual.title).toBe("Another device is using your PC");
    expect(ERRORS.dual.body).toMatch(/another device/i);
    expect(ERRORS.dual.body).toMatch(/joining your PC wasn't possible/i);
    expect(ERROR_NOTES.dual).toMatch(/another device is using your PC/i);
  });

  it("defines settingsNotSaved and notRunning in the error matrix", () => {
    for (const reason of ["settingsNotSaved", "notRunning"] as const) {
      expect(ERROR_ORDER).toContain(reason);
      expect(ERRORS[reason].title.trim().length).toBeGreaterThan(0);
      expect(ERRORS[reason].body.trim().length).toBeGreaterThan(0);
      expect(ERROR_NOTES[reason].trim().length).toBeGreaterThan(0);
    }
  });

  it("says the panic hotkey stops this PC", () => {
    const panic = HOTKEYS.find((h) => h.keys === "Ctrl+Shift+X");
    expect(panic?.label).toMatch(/Stop your PC/i);
  });
});
