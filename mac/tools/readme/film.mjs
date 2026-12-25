// node film.mjs <out.webp> : plays the app through once with the made-up user and saves it as a moving picture.
// Needs built pages (../../pages/out), Google Chrome, ffmpeg and img2webp.
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { H, W, openStage, sleep } from "./stage.mjs";
const out = process.argv[2] ?? "film.webp", width = 1000, fps = 15;
const s = await openStage({ scale: 1 });
const frames = [];
s.heard["Page.screencastFrame"] = (f) => { frames.push([f.metadata.timestamp, Buffer.from(f.data, "base64")]); s.send("Page.screencastFrameAck", { sessionId: f.sessionId }).catch(() => {}); };
try {
  await s.open("?s=LoggedOut&mouse#/login"); await sleep(1200);
  await s.send("Page.startScreencast", { format: "png", maxWidth: W, maxHeight: H, everyNthFrame: 1 });
  await sleep(900);
  await s.click("input[type=email]", 700); await s.type("sam@example.com", 38);
  await s.click("input[type=password]", 450); await s.type("not-a-real-one", 55); await sleep(500);
  await s.click(".au-submit", 500);
  await s.js("new Promise(r=>{const t=setInterval(()=>{if(location.hash==='#/'&&document.querySelector('.vega-dock')){clearInterval(t);r(1)}},50)})");
  await sleep(2600);
  await s.click("[aria-label='Ask Vega']", 800); await sleep(900);
  await s.type("make it 1440p", 60); await sleep(250);
  await s.click("[aria-label='Ask']", 450); await sleep(1300);
  await s.click(".vega-do[data-main]", 500); await sleep(1500);
  await s.js("dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))"); await sleep(500);
  await s.click("[role=switch][aria-label^='Start']", 800); await sleep(6600);
  if (await s.js("[...document.querySelectorAll('button')].some(b=>/^Connect/.test(b.innerText.trim()))")) await s.click("text=Connect", 500);
  await sleep(4800);
  await s.click("text=History", 800); await sleep(2600);
  await s.send("Page.stopScreencast");
} finally { await s.close(); }
const dir = mkdtempSync(join(tmpdir(), "antcloud-frames-"));
try {
  const start = frames[0][0], length = frames.at(-1)[0] - start; let k = 0, n = 0;
  for (let t = 0; t <= length; t += 1 / fps) { while (frames[k + 1] && frames[k + 1][0] - start <= t) k++; writeFileSync(join(dir, `${String(n++).padStart(5, "0")}.png`), frames[k][1]); }
  mkdirSync(join(dir, "s")); execFileSync("ffmpeg", ["-v", "error", "-framerate", String(fps), "-i", join(dir, "%05d.png"), "-vf", `scale=${width}:-1:flags=lanczos`, join(dir, "s/%05d.png")]);
  const list = readdirSync(join(dir, "s")).sort().map((f) => join(dir, "s", f));
  execFileSync("img2webp", ["-loop", "0", "-mixed", "-min_size", "-d", String(Math.round(1000 / fps)), "-q", "72", "-m", "4", ...list, "-o", out]);
  console.log(`${frames.length} pictures seen, ${n} kept, ${length.toFixed(1)} s`);
  if (process.argv[3]) execFileSync("ffmpeg", ["-v", "error", "-y", "-framerate", String(fps), "-i", join(dir, "s/%05d.png"), "-pix_fmt", "yuv420p", "-crf", "20", process.argv[3]]);
} finally { rmSync(dir, { recursive: true, force: true }); }
