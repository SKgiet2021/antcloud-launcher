// Shows the real app screens in a browser with made-up data, as if the Windows app were
// there. Needs the "ui" dev server (port 3000). Never part of the app.
//   http://localhost:3010/?s=Streaming#/streaming
// s: Idle LoggedOut Starting Booting Ready Offer Streaming KeepAlive Cooldown Error (&e=reason)
// &queue=1 waits for a free host, &low=1 is nearly out of minutes, &new=1 has no history.
import http from "node:http";
import net from "node:net";
import { readFileSync } from "node:fs";
const host = readFileSync(new URL("./sample-host.js", import.meta.url), "utf8");
const asUi = (h) => ({ ...h, host: "localhost:3000", ...(h.origin && { origin: "http://localhost:3000" }) });
http
  .createServer((req, res) => {
    const headers = { ...asUi(req.headers), "accept-encoding": "identity" };
    const up = http.request({ port: 3000, path: req.url, method: req.method, headers }, (r) => {
      if (!String(r.headers["content-type"]).includes("text/html")) {
        res.writeHead(r.statusCode, r.headers);
        return void r.pipe(res);
      }
      let html = "";
      r.setEncoding("utf8").on("data", (c) => (html += c)).on("end", () => {
        const { "content-length": _, ...rest } = r.headers;
        res.writeHead(r.statusCode, rest);
        res.end(html.replace("<head>", () => `<head><script>${host}</script>`));
      });
    });
    up.on("error", () => res.writeHead(502).end("Start the ui dev server first."));
    req.pipe(up);
  })
  // The dev page does not start without its live-reload socket.
  .on("upgrade", (req, socket, head) => {
    const up = net.connect(3000, "localhost", () => {
      const lines = Object.entries(asUi(req.headers)).map(([k, v]) => `${k}: ${v}`);
      up.write(`GET ${req.url} HTTP/1.1\r\n${lines.join("\r\n")}\r\n\r\n`);
      up.write(head);
      up.pipe(socket).pipe(up);
    });
    up.on("error", () => socket.destroy());
    socket.on("error", () => up.destroy());
  })
  .listen(3010, "127.0.0.1", () => console.log("http://localhost:3010"));
