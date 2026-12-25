// node art.mjs <folder> : draws the moving banner (hero.svg) and the "how it fits together" picture (parts.svg).
// Both carry their own fonts, because a picture on GitHub cannot load any.
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const out = process.argv[2] ?? ".", mac = join(import.meta.dirname, "../..");
const b64 = (f) => readFileSync(join(mac, f)).toString("base64");
const font = (family, weight, file) => `@font-face{font-family:${family};font-weight:${weight};src:url(data:font/woff2;base64,${b64(`pages/public/fonts/${file}.woff2`)}) format("woff2")}`;
const mark = (x, y, s) => `<image x="${x}" y="${y}" width="${s}" height="${s}" href="data:image/svg+xml;base64,${b64("app/Icon/antcloud-mark.svg")}"/>`;
const C = { board: "#070b0a", ground: "#0f1413", plate: "#151b1a", line: "#26302e", ink: "#eef3f2", dim: "#93a09d", mint: "#3dd6c4", amber: "#efb457", rose: "#ff5a7a" };
const fonts = font("SG", 600, "space-grotesk-600") + font("SG", 400, "space-grotesk-400") + font("Plex", 400, "plex-mono-400");
const still = "@media (prefers-reduced-motion:reduce){*{animation-duration:.001s!important;animation-iteration-count:1!important;animation-fill-mode:forwards!important}}";

function hero() {
  const cx = 905, cy = 226, r = 158, sweep = 270, from = 135, len = (Math.PI * 2 * r * sweep) / 360, level = 118 / 156;
  const p = (deg, rr) => [cx + rr * Math.cos((deg * Math.PI) / 180), cy + rr * Math.sin((deg * Math.PI) / 180)].map((n) => n.toFixed(1)).join(" ");
  const arc = (rr, a, b) => `M${p(a, rr)}A${rr} ${rr} 0 ${b - a > 180 ? 1 : 0} 1 ${p(b, rr)}`;
  const ticks = [0, 25, 50, 75, 100, 125, 150].map((h) => { const a = from + (h / 156) * sweep; return `<path d="M${p(a, r - 14)}L${p(a, r - (h % 50 ? 20 : 27))}" stroke="${C.dim}" stroke-width="1.5"/>` + (h % 50 ? "" : `<text x="${p(a, r - 44).split(" ")[0]}" y="${+p(a, r - 44).split(" ")[1] + 4}" class="tick">${h}</text>`); }).join("");
  const roll = (x, to, i, size = 70) => { const n = 20 + to; return `<g clip-path="url(#row)"><g class="roll" style="--to:${-n * size}px;animation-delay:${i * 0.09}s">${Array.from({ length: n + 1 }, (_, k) => `<text x="${x}" y="${cy + 12 + k * size}" class="num">${k % 10}</text>`).join("")}</g></g>`; };
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 430" role="img" aria-label="Antcloud for the Mac. A dial fills up to 118 hours, a lever is pulled and the cloud PC turns on.">
<style>${fonts}
.h1{font:600 82px SG;fill:${C.ink};letter-spacing:-2px}.sub{font:400 27px SG;fill:${C.dim}}.tick{font:400 13px SG;fill:${C.dim};text-anchor:middle}.num{font:400 64px Plex;fill:${C.ink};text-anchor:middle}.unit{font:400 25px SG;fill:${C.dim}}.chip{font:400 15px SG;text-anchor:middle}
.fill{stroke-dasharray:${len};animation:fill 11s cubic-bezier(.2,.75,.2,1) infinite}
@keyframes fill{0%,3%{stroke-dashoffset:${len}}20%,96%{stroke-dashoffset:${(len * (1 - level)).toFixed(1)}}100%{stroke-dashoffset:${len}}}
.needle{transform-origin:${cx}px ${cy}px;animation:needle 11s cubic-bezier(.2,.75,.2,1) infinite}
@keyframes needle{0%,3%{transform:rotate(0)}20%,96%{transform:rotate(${(sweep * level).toFixed(1)}deg)}100%{transform:rotate(0)}}
.roll{animation:roll 11s cubic-bezier(.2,.75,.2,1) infinite}@keyframes roll{0%,3%{transform:none}20%,96%{transform:translateY(var(--to))}100%{transform:none}}
.knob{animation:knob 11s cubic-bezier(.3,1.4,.5,1) infinite}@keyframes knob{0%,36%{transform:none}41%,92%{transform:translateY(-34px)}97%,100%{transform:none}}
.on{animation:on 11s linear infinite}@keyframes on{0%,40%{opacity:0}43%,92%{opacity:1}95%,100%{opacity:0}}
.off{animation:off 11s linear infinite}@keyframes off{0%,40%{opacity:1}43%,92%{opacity:0}95%,100%{opacity:1}}
.wave{transform-origin:${cx}px ${cy}px;animation:wave 11s ease-out infinite;opacity:0}@keyframes wave{0%,40%{opacity:0;transform:scale(1)}41%{opacity:.75}56%,100%{opacity:0;transform:scale(1.32)}}
.glow{animation:glow 11s ease-in-out infinite}@keyframes glow{0%,40%{opacity:.3}46%,92%{opacity:1}97%,100%{opacity:.3}}
.mark{animation:rise 1.1s cubic-bezier(.2,.8,.2,1) both}@keyframes rise{from{opacity:0;transform:translateY(14px)}}${still}</style>
<defs><radialGradient id="g" cx="${cx}" cy="${cy}" r="330" gradientUnits="userSpaceOnUse"><stop stop-color="#12463f"/><stop offset="1" stop-color="#12463f" stop-opacity="0"/></radialGradient>
<clipPath id="card"><rect width="1200" height="430" rx="26"/></clipPath><clipPath id="row"><rect x="${cx - 130}" y="${cy - 48}" width="260" height="74"/></clipPath>
<linearGradient id="fade" x2="0" y2="1"><stop stop-color="#fff" stop-opacity="0"/><stop offset=".22" stop-color="#fff"/><stop offset=".78" stop-color="#fff"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient><mask id="soft"><rect x="${cx - 130}" y="${cy - 48}" width="260" height="74" fill="url(#fade)"/></mask></defs>
<g clip-path="url(#card)"><rect width="1200" height="430" fill="${C.ground}"/><rect class="glow" width="1200" height="430" fill="url(#g)"/>
<g class="mark">${mark(66, 92, 92)}<text x="68" y="262" class="h1">Antcloud</text><text x="72" y="308" class="sub">Your cloud gaming PC,</text><text x="72" y="342" class="sub">in a proper Mac app.</text></g>
<g fill="none"><circle class="wave" cx="${cx}" cy="${cy}" r="${r}" stroke="${C.mint}" stroke-width="3"/><path d="${arc(r, from, from + sweep)}" stroke="${C.line}" stroke-width="11"/><path class="fill" d="${arc(r, from, from + sweep)}" stroke="${C.mint}" stroke-width="11"/><path d="${arc(r + 15, from, from + 34)}" stroke="${C.amber}" stroke-width="3"/>${ticks}
<path class="needle" d="M${p(from, r - 13)}L${p(from, r + 14)}" stroke="${C.ink}" stroke-width="3"/></g>
<g mask="url(#soft)">${roll(cx - 74, 1, 0)}${roll(cx - 34, 1, 1)}${roll(cx + 6, 8, 2)}</g><text x="${cx + 36}" y="${cy + 12}" class="unit">h left</text>
<g transform="translate(${cx} ${cy + 56})"><rect x="-54" y="-17" width="108" height="34" rx="17" fill="${C.plate}" stroke="${C.line}"/><text y="5" class="chip off" fill="${C.dim}">PC is off</text><g class="on"><circle cx="-34" r="4" fill="${C.mint}"/><text x="7" y="5" class="chip" fill="${C.ink}">PC is on</text></g></g>
<g transform="translate(${cx} 356)"><rect x="-31" y="-42" width="62" height="98" rx="17" fill="${C.plate}" stroke="${C.line}"/><path d="M0-26V30" stroke="${C.board}" stroke-width="9" stroke-linecap="round"/><path class="on" d="M0-16V30" stroke="${C.mint}" stroke-width="9" stroke-linecap="round"/><g class="knob"><rect x="-23" y="16" width="46" height="28" rx="9" fill="#2b3634"/><path d="M-9 30H9" stroke="${C.ink}" stroke-width="2" stroke-linecap="round"/></g></g></g></svg>`;
}

function parts() {
  const box = (x, y, w, h, title, by, what, hot) => `<g transform="translate(${x} ${y})"><rect width="${w}" height="${h}" rx="18" fill="${C.plate}" stroke="${hot ?? C.line}" stroke-width="1.5"/><text x="22" y="37" class="t">${title}</text><text x="${w - 22}" y="36" class="b" text-anchor="end">${by}</text>${what.map((l, i) => `<text x="22" y="${64 + i * 22}" class="w">${l}</text>`).join("")}</g>`;
  const wire = (d, colour = C.mint, back) => `<path d="${d}" stroke="${C.line}" stroke-width="2"/><path class="flow${back ? " back" : ""}" d="${d}" stroke="${colour}" stroke-width="2.5" stroke-linecap="round"/>`;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 520" role="img" aria-label="How the parts fit together: the Swift window shows the Next.js pages and runs the .NET engine. The engine starts the stream window and the Go link. All three reach the cloud PC.">
<style>${font("SG", 600, "space-grotesk-600") + font("SG", 400, "space-grotesk-400")}.t{font:600 21px SG;fill:${C.ink}}.b{font:400 15px SG;fill:${C.mint}}.w{font:400 15.5px SG;fill:${C.dim}}.z{font:600 17px SG;fill:${C.dim}}.l{font:400 14px SG;fill:${C.dim}}
.flow{stroke-dasharray:3 27;animation:flow 1.5s linear infinite}.back{animation-direction:reverse}.play{animation:play 3s ease-in-out infinite}@keyframes play{50%{opacity:.35}}@keyframes flow{to{stroke-dashoffset:-30}}${still}</style>
<rect width="1200" height="520" rx="26" fill="${C.ground}"/><rect x="28" y="28" width="786" height="464" rx="22" fill="${C.board}" stroke="${C.line}"/><text x="54" y="66" class="z">Your Mac</text><rect x="910" y="28" width="262" height="464" rx="22" fill="${C.board}" stroke="${C.line}"/><text x="936" y="66" class="z">Your cloud PC</text>
<g fill="none">${wire("M214 200V262")}${wire("M374 316H434")}${wire("M604 372V400H604", C.mint)}${wire("M604 262V200")}${wire("M774 140H936", C.rose, true)}${wire("M774 440H936", C.amber)}${wire("M774 316C850 316 850 250 936 250", C.mint)}</g>
${box(54, 88, 320, 112, "Pages", "Next.js, React", ["Every screen you see,", "shown inside the window"])}
${box(54, 262, 320, 110, "Window", "Swift, AppKit", ["Title bar, menus, alerts,", "keeps the Mac awake"], C.mint)}
${box(434, 88, 340, 112, "Stream window", "C++, Qt 6, Metal", ["Picture, sound, mouse, controller.", "Records too. A fork of Moonlight."])}
${box(434, 262, 340, 110, "Engine", ".NET 10", ["Sign-in, starting the PC, the queue,", "minutes, history, microphone"])}
${box(434, 400, 340, 78, "Link", "Go, Tailscale", ["Clipboard text and the games list"])}
<g transform="translate(936 88)"><rect width="210" height="284" rx="18" fill="${C.plate}" stroke="${C.line}" stroke-width="1.5"/><text x="22" y="37" class="t">Windows</text><g fill="none" stroke="${C.dim}" stroke-width="2"><rect x="42" y="66" width="126" height="82" rx="9"/><path d="M84 166h42M105 148v18"/></g><path class="play" d="M96 92v30l25-15z" fill="${C.mint}"/><text x="22" y="206" class="w">Your games and saves</text><text x="22" y="228" class="w">on a real graphics</text><text x="22" y="250" class="w">card, far away</text></g><g transform="translate(936 400)"><rect width="210" height="78" rx="18" fill="${C.plate}" stroke="${C.line}" stroke-width="1.5"/><text x="22" y="37" class="t">Helper</text><text x="22" y="62" class="w">Same Go program</text></g>
<text x="842" y="128" class="l">video</text><text x="848" y="430" class="l">text</text></svg>`;
}
writeFileSync(join(out, "hero.svg"), hero()); writeFileSync(join(out, "parts.svg"), parts());
