// The built pages, the made-up user, and a hidden Chrome to look at them with. Used by film.mjs and stills.mjs.
import http from "node:http";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { extname, join, normalize } from "node:path";
const here = import.meta.dirname, out = join(here, "../../pages/out");
const host = readFileSync(join(here, "../ui-preview/sample-host.js"), "utf8") + readFileSync(join(here, "film-host.js"), "utf8");
const types = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".woff2": "font/woff2", ".png": "image/png", ".svg": "image/svg+xml", ".md": "text/plain" };
export const W = 1240, H = 766;
export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
export async function openStage({ scale = 1.5 } = {}) {
  const server = http.createServer((q, r) => {
    let f = normalize(decodeURIComponent(q.url.split("?")[0])); if (f === "/") f = "/index.html";
    const p = join(out, f); if (!p.startsWith(out) || !existsSync(p)) return void r.writeHead(404).end();
    let b = readFileSync(p); const t = extname(p);
    if (t === ".html") b = b.toString().replace("<head>", () => `<head><script>${host}</script>`);
    if (t === ".js") b = b.toString().replaceAll('"antcloud:"', '"http:"'); // draw the Mac title bar
    r.writeHead(200, { "content-type": types[t] ?? "application/octet-stream" }).end(b);
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const base = `http://127.0.0.1:${server.address().port}/`;
  const dir = mkdtempSync(join(tmpdir(), "antcloud-film-"));
  const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${dir}`, "--hide-scrollbars", "--no-first-run", "--mute-audio", `--window-size=${W},${H}`, "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
  const port = await new Promise((r) => { let s = ""; chrome.stderr.on("data", (d) => { s += d; const m = s.match(/127\.0\.0\.1:(\d+)\//); if (m) r(m[1]); }); });
  const tab = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((t) => t.type === "page");
  const ws = new WebSocket(tab.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r));
  let id = 0; const wait = new Map(), heard = {};
  ws.onmessage = (e) => { const m = JSON.parse(e.data); if (m.id) { wait.get(m.id)?.(m); wait.delete(m.id); } else heard[m.method]?.(m.params); };
  const send = (method, params = {}) => new Promise((r, j) => { wait.set(++id, (m) => (m.error ? j(new Error(method + ": " + m.error.message)) : r(m.result))); ws.send(JSON.stringify({ id, method, params })); });
  await send("Page.enable"); await send("Runtime.enable");
  await send("Emulation.setDeviceMetricsOverride", { width: W, height: H, deviceScaleFactor: scale, mobile: false });
  const js = async (expression) => { const r = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text); return r.result.value; };
  // A CSS selector, or "text=Start PC" for the smallest thing on the page that says so.
  const where = async (what) => { for (let i = 0; i < 60; i++) { const p = await js(`(()=>{const w=${JSON.stringify(what)};let e;if(w.startsWith("text=")){const t=w.slice(5);e=[...document.querySelectorAll("button,a,label,[role=radio],[role=switch]")].filter(x=>(x.innerText||x.getAttribute("aria-label")||"").trim().startsWith(t)&&x.offsetWidth).pop()}else e=document.querySelector(w);if(!e||!e.getBoundingClientRect().width)return null;const b=e.getBoundingClientRect();return[b.x+b.width/2,b.y+b.height/2]})()`); if (p) return p; await sleep(100); } throw new Error("Not on the page: " + what); };
  let at = [W * 0.72, H * 0.9];
  const draw = (x, y) => js(`(m=>{if(m)m.style.transform="translate(${x}px,${y}px)"})(document.getElementById("film-mouse"))`);
  const move = async (what, ms = 650) => { const to = Array.isArray(what) ? what : await where(what), from = at, n = Math.round(ms / 25); for (let i = 1; i <= n; i++) { const t = i / n, k = t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2; at = [from[0] + (to[0] - from[0]) * k, from[1] + (to[1] - from[1]) * k]; await Promise.all([draw(...at), send("Input.dispatchMouseEvent", { type: "mouseMoved", x: at[0], y: at[1] }), sleep(25)]); } };
  const click = async (what, ms) => { await move(what, ms); await js(`(m=>{m.classList.remove("press");void m.offsetWidth;m.classList.add("press")})(document.getElementById("film-mouse"))`); for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, x: at[0], y: at[1], button: "left", clickCount: 1 }); };
  const type = async (text, ms = 45) => { for (const c of text) { await send("Input.insertText", { text: c }); await sleep(ms); } };
  const open = async (path) => { await send("Page.navigate", { url: "about:blank" }); await send("Page.navigate", { url: base + path }); await sleep(1500); await js("document.fonts.ready.then(()=>1)"); await draw(...at); };
  const shot = async () => Buffer.from((await send("Page.captureScreenshot", { format: "png" })).data, "base64");
  const close = async () => { ws.close(); chrome.kill(); server.close(); await sleep(500); rmSync(dir, { recursive: true, force: true, maxRetries: 5 }); };
  return { send, js, move, click, type, open, shot, close, heard, sleep };
}
