import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { HELPER_INSTALL_LINE, HELPER_REMOVE_LINE, SETUP_SHA256 } from "@/lib/nova/helperInstall";

const script = readFileSync(join(__dirname, "../../link/package/setup.ps1"), "latin1");
/** The script without its comments. */
const code = script
  .split("\n")
  .filter((line) => !line.trim().startsWith("#"))
  .join("\n");
const said = [...code.matchAll(/(?:Fail|Write-Host) '([^']*)'/g)].map((match) => match[1]);
const at = (text: string) => {
  const index = code.indexOf(text);
  expect(index, text).toBeGreaterThan(-1);
  return index;
};

describe("the setup script for the PC", () => {
  it("is plain ASCII, which Windows PowerShell reads the same whatever GitHub calls the file", () => {
    expect(script).toMatch(/^[\t\r\n\x20-\x7e]*$/);
  });

  it("runs only as a whole, so a download that was cut off runs nothing", () => {
    expect(code.trim().startsWith("& {")).toBe(true);
    expect(code.trim().endsWith("}")).toBe(true);
    expect(code.split("{").length).toBe(code.split("}").length);
  });

  it("checks the fingerprint before anything of the download is used", () => {
    const download = at("Invoke-WebRequest");
    const check = at("$hash -ne $Sha256.Trim()");
    expect(check).toBeGreaterThan(download);
    for (const use of ["Put-File $new", "Start-Process"]) {
      expect(code.indexOf(use, download), use).toBeGreaterThan(check);
    }
  });

  it("uses up the word that asks for a removal, so the same window can install again", () => {
    expect(at("Remove-Item Env:ANTCLOUD_HELPER")).toBeLessThan(at("    try {\n        if (-not $env:LOCALAPPDATA)"));
    expect(code.split("$env:ANTCLOUD_HELPER").length - 1).toBe(1);
  });

  it("leaves a helper alone that is already the right one and runs", () => {
    const same = at("(Test-Same $found.Exe) -and (Test-Running $found.Exe)");
    expect(same).toBeLessThan(at("Invoke-WebRequest"));
  });

  it("installs again when the file is gone, for example because Windows took it away", () => {
    const gone = at("-not (Test-Path -LiteralPath $found.Exe)) { $found.Exe = $null }");
    expect(gone).toBeLessThan(at("$hadExe = Test-Path"));
    expect(said).not.toContain("I could not find the installed Antcloud Link. Nothing was changed.");
  });

  it("can make and read the Startup shortcut when the user name has letters of another language", () => {
    expect(code.split("Shell.Application").length - 1).toBeGreaterThanOrEqual(1);
    expect(at("function Save-Shortcut")).toBeLessThan(at("Save-Shortcut $lnk $exe"));
    expect(at("function Read-Shortcut")).toBeLessThan(at("Read-Shortcut $_.FullName"));
  });

  it("downloads without the question Windows asks since December 2025", () => {
    for (const line of code.split("\n").filter((l) => l.includes("Invoke-WebRequest"))) {
      expect(line).toContain("-UseBasicParsing");
    }
  });

  it("says something before the long download", () => {
    expect(at("Write-Host 'Downloading the Antcloud helper.")).toBeLessThan(at("Invoke-WebRequest"));
  });

  it("tells how to turn on a helper that was turned off", () => {
    expect(at("'AntcloudLink\\host\\off'")).toBeGreaterThan(at("function Show-Next"));
    expect(said.join("\n")).toContain("choose Turn on");
  });

  it("deletes the sign-in only when asked to forget", () => {
    const forget = at("if ($forget) {");
    expect(at("$forget = $mode -eq 'forget' -and")).toBeLessThan(forget);
    expect(at("'AntcloudLink\\host'")).toBeGreaterThan(-1);
    expect(at("Remove-Item -LiteralPath $saved -Recurse")).toBeGreaterThan(forget);
  });

  it("speaks plainly and tells where the dot is", () => {
    expect(said.length).toBeGreaterThan(10);
    for (const line of said) expect(line).not.toMatch(/checksum|SHA|hash|release/i);
    const next = said.join("\n");
    expect(next).toContain("small arrow (^) next to the clock");
    expect(next).toContain("Protection history");
  });

  it("stops or removes only the installed copy or the one the host shortcut points to", () => {
    const find = code.slice(at("function Find-Installed"), at("    try {\n        if (-not $env:LOCALAPPDATA)"));
    expect(find).not.toContain("Get-Process");
    expect(find).toContain("$exe = $link.Target");
    expect(code).not.toContain("$loose");
    const stops = [...code.matchAll(/Stop-Helper\s+(\S+)/g)].map((match) => match[1]);
    expect(stops.length).toBeGreaterThan(0);
    for (const stop of stops) expect(stop).toBe("$exe");
    expect(code).toContain("$default = Join-Path $env:LOCALAPPDATA 'AntcloudLink\\bin\\antcloud-link.exe'");
    expect(code).toContain("if (@($default, \"$default.old\", \"$default.new\")");
  });
});

describe("the lines typed into PowerShell", () => {
  it.each([
    ["install", HELPER_INSTALL_LINE],
    ["remove", HELPER_REMOVE_LINE],
  ])("%s is one line from this app's own release, over https", (_name, line) => {
    expect(line).toMatch(/^[\x20-\x7e]+$/);
    expect(line.match(/https?:\/\/[^\s';]+/g)).toEqual([
      "https://github.com/SKgiet2021/antcloud-launcher/releases/download/helper-2/setup.ps1",
    ]);
  });

  it("knows the setup script; after a change run mac/link/package/release.sh", () => {
    const file = readFileSync(join(__dirname, "../../link/package/setup.ps1"));
    expect(SETUP_SHA256).toBe(createHash("sha256").update(file).digest("hex").toUpperCase());
  });

  it.each([
    ["install", HELPER_INSTALL_LINE],
    ["remove", HELPER_REMOVE_LINE],
  ])("%s runs the script only when it is the known one", (_name, line) => {
    expect(line).not.toMatch(/\|\s*iex/);
    expect(line.split("iex").length).toBe(2);
    expect(line).toContain(`.Hash -eq '${SETUP_SHA256}'){iex $s}else{'`);
  });

  it("the remove line takes the sign-in on the PC with it, and always clears the request", () => {
    const forget = HELPER_REMOVE_LINE.indexOf("$env:ANTCLOUD_HELPER='forget';");
    const tryAt = HELPER_REMOVE_LINE.indexOf("try{");
    const setupAt = HELPER_REMOVE_LINE.indexOf("$s=irm");
    const iexAt = HELPER_REMOVE_LINE.indexOf("iex $s");
    const finallyText = "}finally{$env:ANTCLOUD_HELPER='';};";
    const finallyAt = HELPER_REMOVE_LINE.indexOf(finallyText);
    expect(forget).toBe(0);
    expect(tryAt).toBeGreaterThan(forget);
    expect(setupAt).toBeGreaterThan(tryAt);
    expect(iexAt).toBeGreaterThan(setupAt);
    expect(finallyAt).toBeGreaterThan(iexAt);
    expect(finallyAt + finallyText.length).toBe(HELPER_REMOVE_LINE.length);
    expect(HELPER_REMOVE_LINE.split("try{").length).toBe(2);
    expect(HELPER_REMOVE_LINE.split("$env:ANTCLOUD_HELPER=").length).toBe(3);
    expect(script).toContain("'forget'");
  });

  it("the install line starts by clearing a leftover remove request", () => {
    expect(HELPER_INSTALL_LINE.indexOf("$env:ANTCLOUD_HELPER='';")).toBe(0);
    expect(HELPER_INSTALL_LINE.indexOf("$env:ANTCLOUD_HELPER='';")).toBeLessThan(HELPER_INSTALL_LINE.indexOf("$s=irm"));
    expect(HELPER_INSTALL_LINE).not.toContain("'forget'");
  });

  it.each([
    ["install", HELPER_INSTALL_LINE],
    ["remove", HELPER_REMOVE_LINE],
  ])("%s stays one line and runs the same thing when typed twice in a row", (_name, line) => {
    expect(line.endsWith(";")).toBe(true);
    const twice = line + line;
    expect(twice).toMatch(/^[\x20-\x7e]+$/);
    expect(twice.split("$s=irm").length).toBe(3);
    expect(twice.split("iex $s").length).toBe(3);
  });
});
