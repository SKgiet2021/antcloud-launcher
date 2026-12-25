// node stills.mjs <folder> : one picture of each page, with the made-up user.
import { mkdirSync, writeFileSync } from "node:fs";
import { openStage, sleep } from "./stage.mjs";
const dir = process.argv[2] ?? "stills"; mkdirSync(dir, { recursive: true });
const only = process.argv[3]?.split(",");
const pages = {
  "sign-in": "?s=LoggedOut#/login", home: "?s=Idle#/", games: "?s=Idle#/games", starting: "?s=Booting#/launch", streaming: "?s=Streaming&rec=on#/streaming",
  "kept-on": "?s=KeepAlive#/keepalive", history: "?s=Idle#/history", "speed-test": "?s=Idle#/speedtest", picture: "?s=Idle#/stream-settings", settings: "?s=Idle#/settings", error: "?s=Error#/errors/vmissue", vega: "?s=Idle#/",
};
const s = await openStage({ scale: 2 });
try { for (const [name, path] of Object.entries(pages)) { if (only && !only.includes(name)) continue; await s.open(path); await sleep(1800); if (name === "vega") { await s.click("[aria-label='Ask Vega']"); await sleep(900); } writeFileSync(`${dir}/${name}.png`, await s.shot()); console.log(name); } } finally { await s.close(); }
