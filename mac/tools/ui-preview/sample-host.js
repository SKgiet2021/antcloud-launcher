(() => {
  const q = new URLSearchParams(location.search);
  const want = q.get("s") ?? "Idle";
  const offer = want === "Offer";
  const state = offer ? "Ready" : want;
  const now = Date.now();
  const min = 60_000;
  const low = q.has("low");
  const left = low ? 38 : 7103;
  const plan = {
    accountName: "Sam", accountLastName: "Lee", accountEmail: "sam@example.com", accountLocation: "India",
    emailVerified: true, vmId: 1234, planName: "Supultimate", subscriptionStatus: "paid",
    renewDate: new Date(now + 10 * 1440 * min).toISOString(), totalMinutes: 9360, usedMinutes: 9360 - left,
    leftMinutes: left, daysLeft: 10, isNightPlan: false, isBasic: false, isPaid: true,
  };
  const settings = {
    preset: "Custom", resolution: "P1080", aspectRatio: "R16x9", customWidth: 1920, customHeight: 1080, fps: 120,
    bitrateKbps: 21500, codec: "Hevc", decoder: "Hardware", hdr: false, yuv444: false, audio: "Stereo", audioOnHost: false,
    displayMode: "Fullscreen", vsync: false, framePacing: true, packetSize: 1328, minimumLatencyMs: 5,
    captureSystemKeys: "Fullscreen", keepAwake: true, quitAfter: false, muteOnFocusLoss: true, backgroundGamepad: false,
    multiController: true, absoluteMouse: false, mouseButtonsSwap: false, touchscreenTrackpad: true, gameOptimizations: true,
    reverseScrollDirection: false, swapGamepadButtons: false, nightMode: false, showPerformanceOverlay: false, autoPair: true,
    autoFallback: true, recommendProfile: true, openAtLogin: true, preflight: true, resumePreset: true, confirmStop: false,
    reduceMotion: false, recordFps: 120, recordBitrateKbps: 20000, recordHardware: true, recordSystemAudio: true,
    recordMic: true, screenshotFormat: "PNG", leaveAction: "Ask", clipboardSync: true, micOn: q.has("mic"),
  };
  const session = (id, hoursAgo, minutes, over) => ({
    id, start: new Date(now - hoursAgo * 60 * min).toISOString(), minutes, held: 0, ended: "you", kind: "stream",
    bytesDown: minutes * 25.5e6, bytesUp: minutes * 1.7e6, avgPingMs: 60, error: null,
    settings: { resolution: "P1080", fps: 120, bitrateKbps: 21500, codec: "Hevc" }, ...over,
  });
  const history = q.has("new") ? [] : [
    session("a", 5, 35), session("b", 8, 2), session("c", 9, 10, { held: 6 }), session("d", 26, 94), session("e", 31, 1),
    session("f", 52, 143), session("g", 75, 61, { ended: "error", error: "videonotstarting" }), session("h", 99, 188), session("i", 150, 77),
  ];
  const snapshot = {
    state, vmIp: ["Ready", "Streaming", "KeepAlive", "Connecting"].includes(state) ? "103.0.113.20" : null,
    queuePosition: q.has("queue") ? -1 : null, queueAttempt: q.has("queue") ? 7 : null,
    queueNextAttemptAt: q.has("queue") ? new Date(now + 21_000).toISOString() : null,
    queueLastResult: q.has("queue") ? "all hosts busy" : null, timeLeftMinutes: left,
    error: state === "Error" ? q.get("e") ?? "vmissue" : null, keepAliveEnabled: state === "KeepAlive",
    reconnectOffered: offer, updatedAt: new Date(now).toISOString(),
  };
  const environment = {
    machine: { name: "Unknown", region: "India", rttMs: 0, ip: snapshot.vmIp ?? "—", spec: "Unknown" }, caps: null,
    client: { version: "6.1.0.0", path: "C:\\Programs\\Antcloud\\client\\Antcloud.exe", hash: "9f2c41" }, launcherVersion: "1.1.7",
    latestVersion: null, updating: false, updateProgress: null, maintenance: q.get("m") ?? "none", windowsTest: false,
  };
  const speed = {
    completedAt: new Date(now - 20 * min).toISOString(), latencyMs: 62, latencyMinMs: 58, latencyMaxMs: 81, jitterMs: 3.1,
    lossPercent: 0, downloadMbps: 88.4, uploadMbps: 31.2, samples: [61, 62, 60, 64, 63, 81, 62, 61, 60, 62, 63, 62], verdict: "good",
    suggested: { bitrateKbps: 25000, resolution: "1080", fps: 120, downloadHeadroomKbps: 63000 },
  };
  const recording = {
    state: "Idle", filePath: null, elapsedMs: 0, width: 1920, height: 1080, fps: 60, bitrateKbps: 20000, hardware: true,
    audio: "none", processCpuPercent: 0, workingSetBytes: 266e6, diskFreeBytes: 54e9, fileBytes: 0,
  };
  // ?rec=on | paused | saved | error; the buttons work too.
  const VIDEO = "C:\\Users\\Sam\\Videos\\Antcloud\\Antcloud 2026-12-23 18-42-10.mp4";
  const setRec = (patch) => { Object.assign(recording, patch); emit("recording.changed", { ...recording }); return { ...recording }; };
  const wantRec = q.get("rec");
  if (wantRec) Object.assign(recording, { elapsedMs: 84000, fileBytes: 212e6, filePath: VIDEO, audio: "system+mic", processCpuPercent: 4,
    state: { on: "Recording", paused: "Paused", saved: "Idle", error: "Error" }[wantRec], error: wantRec === "error" ? "The disk is full. Free some space and record again." : null });
  setInterval(() => { if (recording.state === "Recording") setRec({ elapsedMs: recording.elapsedMs + 500, fileBytes: recording.fileBytes + 1.25e6 }); }, 500);
  const logs = ["host started", "plan: Supultimate 7103 min left", "session.importSaved ok", "clipboard: agent connected at 127.0.0.1"]
    .map((msg, i) => ({ t: new Date(now - (5 - i) * 4000).toISOString(), level: i === 1 ? "warn" : "info", msg }));
  // ?games=none | old | few; covers are drawn here so no real game art is needed.
  const paint = (w, h, a, b, text) => "data:image/svg+xml;utf8," + encodeURIComponent(
    `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><defs><linearGradient id="g" x2="1" y2="1"><stop stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient></defs><rect width="100%" height="100%" fill="url(#g)"/><text x="50%" y="${h * 0.8}" fill="#fff" font-family="Arial" font-weight="700" font-size="${w / 8}" text-anchor="middle">${text}</text></svg>`);
  const game = (id, name, source, shape, colors, daysAgo) => ({
    id, name, source, shape, art: shape ? id.replace(/\W/g, "") : null,
    lastPlayed: daysAgo == null ? 0 : Math.round(now / 1000 - daysAgo * 86400), shown: source !== "shortcut", colors,
  });
  const want2 = q.get("games");
  const allGames = want2 === "none" || want2 === "old" ? [] : [
    game("steam:1", "Harbor Lights", "steam", "tall", ["#1d4e6b", "#e08a4b"], 0),
    game("steam:2", "Iron Orchard", "steam", "tall", ["#5b1f2a", "#d8b04a"], 1),
    game("steam:3", "Night Freight", "steam", "wide", ["#20304f", "#5f8fd6"], 3),
    game("epic:4", "Paper Kingdoms", "epic", "icon", ["#3a7d44", "#c5e063"]),
    game("steam:5", "Tidebreaker", "steam", "tall", ["#0f5c5c", "#7de0d0"], 9),
    game("steam:6", "A very long game name that never seems to end", "steam", null, null, 20),
    game("steam:7", "Ember Road", "steam", "tall", ["#6b2d1d", "#f0a35c"], 40),
    game("link:8", "Block Builder", "shortcut", "icon", ["#6a4b2a", "#8fc15a"]),
    game("link:9", "Google Chrome", "shortcut", "icon", ["#888", "#ddd"]),
  ].slice(0, want2 === "few" ? 2 : 99);
  let pendingGame = q.has("pending") ? { id: "steam:2", name: "Iron Orchard" } : null;
  const games = () => ({ helper: want2 === "old" ? "old" : allGames.length ? "ready" : "unknown", pending: pendingGame, games: allGames.map(({ colors, ...g }) => g) });
  const tellGames = () => { emit("games.changed", games()); return games(); };
  const micStatus = () => {
    if (!settings.micOn) return { on: false, state: "off" };
    if (state !== "Streaming") return { on: true, state: "waiting" };
    const error = q.get("mic");
    if (error && error !== "1") return { on: true, state: "error", error };
    return { on: true, state: "live", device: "Microphone (USB Audio)", hearing: q.has("talk") };
  };
  const handlers = {};
  const emit = (e, p) => (handlers[e] ?? []).forEach((h) => h(p));
  const answers = {
    "session.current": () => ({ snapshot, plan: state === "LoggedOut" ? null : plan }),
    "environment.get": () => environment, "history.list": () => history, "logs.tail": () => logs,
    "diagnostics.get": () => ({ generatedAt: new Date(now).toISOString(), lines: logs }), "recording.status": () => recording,
    "recording.start": () => setRec({ state: "Recording", elapsedMs: 0, fileBytes: 0, filePath: VIDEO, audio: "system", processCpuPercent: 4 }),
    "recording.pause": () => setRec({ state: "Paused" }), "recording.resume": () => setRec({ state: "Recording" }),
    "recording.stop": () => { setTimeout(() => setRec({ state: "Idle" }), 900); return setRec({ state: "Finalizing" }); },
    "recording.screenshot": () => ({ ok: true, path: VIDEO.replace(/mp4$/, "png") }), "recording.showInFolder": () => null,
    "settings.get": () => settings,
    "settings.set": (p) => { Object.assign(settings, p); emit("settings.changed", { ...settings }); return { ok: true }; },
    "speedtest.status": () => (q.has("new") ? null : speed), "speedtest.run": () => speed,
    "secondDisplay.status": () => ({ running: false }), "update.check": () => ({ available: false }),
    "link.status": () => ({ available: true, state: state === "Streaming" ? "connected" : "waiting", canSignIn: false }),
    "games.list": games,
    "games.art": ({ id }) => {
      const g = allGames.find((x) => x.id === id);
      const [w, h] = g.shape === "tall" ? [300, 450] : g.shape === "wide" ? [460, 215] : [128, 128];
      return { data: paint(w, h, ...g.colors, g.shape === "icon" ? "" : g.name) };
    },
    "games.show": ({ id, shown }) => { allGames.find((x) => x.id === id).shown = shown; return tellGames(); },
    "games.play": ({ id }) => { pendingGame = { id, name: allGames.find((x) => x.id === id).name }; return tellGames(); },
    "games.cancel": () => { pendingGame = null; return tellGames(); },
    "mic.status": micStatus,
    "mic.set": (p) => { settings.micOn = !!p.on; emit("settings.changed", { ...settings }); emit("mic.changed", micStatus()); return micStatus(); },
    "session.importSaved": () => { if (state === "LoggedOut") throw new Error("No saved session"); return plan; },
  };
  window.nova = {
    invoke: async (m, p) => { await new Promise((r) => setTimeout(r, 20)); return answers[m] ? answers[m](p ?? {}) : { ok: true }; },
    on: (e, h) => { (handlers[e] ??= new Set()).add(h); return () => handlers[e].delete(h); },
  };
  if (state === "Streaming")
    setInterval(() => emit("session.streamStatusChanged", {
      incomingFps: 119.6 + Math.random(), decodingFps: 119.5, latencyMs: 61 + Math.random() * 4, latencyVarianceMs: 3, bitrateKbps: 21500,
      audioChannels: 2, videoWidth: 1920, videoHeight: 1080, videoFps: 120, firstVideoPacket: true, connectionStatus: 0, pingMs: 62,
      networkKbps: 3200, networkDropPercent: 0, jitterDropPercent: 0, decodeTimeMs: 0.6,
    }), 1000);
})();
