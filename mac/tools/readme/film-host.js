// Runs after ../ui-preview/sample-host.js: lets the made-up PC sign in, start, stream and stop.
(() => {
  const invoke = window.nova.invoke, on = window.nova.on, seen = {};
  window.nova.on = (e, h) => { (seen[e] ??= new Set()).add(h); const off = on(e, h); return () => { seen[e].delete(h); off(); }; };
  const emit = (e, p) => [...(seen[e] ?? [])].forEach((h) => h(p));
  let current, plan;
  const ready = invoke("session.current").then((c) => { current = c.snapshot; });
  const go = (state, more = {}) => { Object.assign(current, { state, updatedAt: new Date().toISOString() }, more); emit("session.snapshotChanged", { ...current }); };
  const later = (ms, f) => setTimeout(f, ms);
  const stats = () => { if (current.state !== "Streaming") return; emit("session.streamStatusChanged", {
    incomingFps: 119.4 + Math.random(), decodingFps: 119.5, latencyMs: 18 + Math.random() * 3, latencyVarianceMs: 1.4, bitrateKbps: 21500,
    audioChannels: 2, videoWidth: 2560, videoHeight: 1440, videoFps: 120, firstVideoPacket: true, connectionStatus: 0, pingMs: 18 + Math.random() * 2,
    networkKbps: 20100 + Math.random() * 1400, networkDropPercent: 0, jitterDropPercent: 0, decodeTimeMs: 0.6 }); later(700, stats); };
  const mine = {
    "session.login": async () => { await new Promise((r) => later(1100, r)); later(30, () => go("Idle")); return planNow(); },
    "session.start": () => { go("Starting"); later(1900, () => go("Booting")); later(4600, () => go("Ready", { vmIp: "103.0.113.20" })); return { ok: true }; },
    "session.connect": () => { go("Connecting"); later(1300, () => { go("Streaming"); stats(); }); return { ok: true }; },
    "session.stop": () => { go("Cooldown", { vmIp: null }); later(2500, () => go("Idle")); return { ok: true }; },
    "environment.get": async () => { const e = await invoke("environment.get"); return { ...e, machine: { ...e.machine, name: "Gaming PC", region: "India", rttMs: 18 }, client: { ...e.client, path: "/Applications/Antcloud.app" } }; },
    "games.list": async () => { const g = await invoke("games.list"); return { ...g, games: g.games.map((x) => (x.name.startsWith("A very long") ? { ...x, name: "Moss and Marrow" } : x)) }; },
    "mic.status": () => ({ on: false, state: "off" }),
  };
  const planNow = () => ({ accountName: "Sam", accountLastName: "Lee", accountEmail: "sam@example.com", accountLocation: "India", emailVerified: true, vmId: 1234,
    planName: "Supultimate", subscriptionStatus: "paid", renewDate: new Date(Date.now() + 10 * 864e5).toISOString(), totalMinutes: 9360, usedMinutes: 2257, leftMinutes: 7103,
    daysLeft: 10, isNightPlan: false, isBasic: false, isPaid: true });
  window.nova.invoke = async (m, p) => { await ready; return mine[m] ? mine[m](p) : invoke(m, p); };
  window.film = { go, emit };
  addEventListener("DOMContentLoaded", () => {
    const s = document.createElement("style");
    s.textContent = `.film-dot{position:fixed;top:19px;width:14px;height:14px;border-radius:50%;z-index:99998}
      #film-mouse{position:fixed;left:0;top:0;z-index:99999;pointer-events:none;filter:drop-shadow(0 1px 2px #0008)}
      #film-mouse i{position:absolute;left:-15px;top:-15px;width:34px;height:34px;border-radius:50%;background:#71d6c5;opacity:0;transform:scale(.3)}
      #film-mouse.press i{animation:film-press .45s ease-out} @keyframes film-press{0%{opacity:.55;transform:scale(.3)}100%{opacity:0;transform:scale(1.25)}}`;
    document.head.append(s);
    ["#ff5f57", "#febc2e", "#28c840"].forEach((c, i) => { const d = document.createElement("div"); d.className = "film-dot"; d.style.cssText = `background:${c};left:${19 + i * 23}px`; document.documentElement.append(d); });
    const m = document.createElement("div"); m.id = "film-mouse"; m.hidden = !new URLSearchParams(location.search).has("mouse");
    m.innerHTML = '<i></i><svg width="22" height="30" viewBox="0 0 22 30"><path d="M2 2v21l5.4-5 3.6 8.4 4-1.7-3.6-8.2H19z" fill="#000" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>';
    document.documentElement.append(m);
  });
})();
