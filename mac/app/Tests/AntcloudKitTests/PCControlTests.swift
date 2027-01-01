import Foundation
import Testing
@testable import AntcloudKit

private actor FakeEngine {
    private var replies: [String: [EngineCallResult]]
    private var calls: [(method: String, payload: JSONValue)] = []

    init(_ replies: [String: [EngineCallResult]] = [:]) {
        self.replies = replies
    }

    func call(_ method: String, _ payload: JSONValue) -> EngineCallResult {
        calls.append((method, payload))
        guard var list = replies[method], !list.isEmpty else {
            return .failure(.failed("unexpected \(method)"))
        }
        let next = list.removeFirst()
        replies[method] = list
        return next
    }

    func recorded() -> [(method: String, payload: JSONValue)] {
        calls
    }
}

private actor ShowFlag {
    private var shows: Bool
    private var calls = 0

    init(_ shows: Bool = true) { self.shows = shows }

    func show() -> Bool {
        calls += 1
        return shows
    }

    func count() -> Int { calls }
}

private let settings: JSONValue = .object([
    "resolution": .string("P1080"),
    "fps": .int(120),
    "bitrateKbps": .int(10_000),
])

private func current(
    _ state: String,
    queue: Int? = nil,
    timeLeft: Int? = nil,
    left: Int? = nil,
    onSince: String? = nil,
    hasPlan: Bool = true,
    reconnectOffered: Bool? = nil
) -> EngineCallResult {
    var snapshot: [String: JSONValue] = ["state": .string(state)]
    if let queue { snapshot["queuePosition"] = .int(Int64(queue)) }
    if let timeLeft { snapshot["timeLeftMinutes"] = .int(Int64(timeLeft)) }
    if let onSince { snapshot["onSince"] = .string(onSince) }
    if let reconnectOffered { snapshot["reconnectOffered"] = .bool(reconnectOffered) }
    let plan: JSONValue
    if !hasPlan {
        plan = .null
    } else if let left {
        plan = .object(["leftMinutes": .int(Int64(left))])
    } else {
        plan = .object([:])
    }
    return .success(.object(["snapshot": .object(snapshot), "plan": plan]))
}

private func makeControl(_ engine: FakeEngine, show: ShowFlag = ShowFlag()) -> PCControl {
    PCControl(
        call: { method, payload in await engine.call(method, payload) },
        showStream: { await show.show() }
    )
}

private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.timeZone = TimeZone(secondsFromGMT: 0)
    return Calendar(identifier: .gregorian).date(from: components)!
}

@Suite struct PCControlTests {
    @Test func startFromOffSendsExactlyWhatThePageSends() async {
        let engine = FakeEngine([
            "session.current": [current("Idle", left: 312)],
            "settings.get": [.success(settings)],
            "session.start": [.success(.null)],
        ])
        let reply = await makeControl(engine).start()

        #expect(reply.message == PCMessage.started)
        let recorded = await engine.recorded()
        #expect(recorded.map { $0.method } == ["session.current", "settings.get", "session.start"])
        #expect(recorded[0].payload == .null)
        #expect(recorded[1].payload == .null)
        #expect(recorded[2].payload == .object([
            "settings": settings,
            "keepAlive": .bool(false),
        ]))
    }

    @Test func startLeavesAPcThatIsAlreadyOnOrStartingAlone() async {
        for (state, message) in [
            ("Ready", PCMessage.alreadyOn),
            ("Streaming", PCMessage.alreadyOn),
            ("KeepAlive", PCMessage.alreadyOn),
            ("Starting", PCMessage.alreadyStarting),
            ("Booting", PCMessage.alreadyStarting),
            ("Cooldown", PCMessage.stillShuttingDown),
            ("LoggedOut", PCMessage.signIn),
        ] {
            let engine = FakeEngine(["session.current": [current(state)]])
            let reply = await makeControl(engine).start()
            #expect(reply.message == message)
            #expect((await engine.recorded()).map { $0.method } == ["session.current"])
        }
    }

    @Test func startDismissesAnErrorFirstAndKnowsWhenTheEngineIsNotReady() async {
        let engine = FakeEngine([
            "session.current": [current("Error"), current("Idle")],
            "session.dismissError": [.success(.null)],
            "settings.get": [.success(settings)],
            "session.start": [.success(.null)],
        ])
        let reply = await makeControl(engine).start()
        #expect(reply.message == PCMessage.started)
        #expect((await engine.recorded()).map { $0.method } == [
            "session.current", "session.dismissError", "session.current", "settings.get", "session.start",
        ])

        let offline = FakeEngine(["session.current": [.failure(.notReady)]])
        #expect(await makeControl(offline).start().message == PCMessage.notReady)
        #expect((await offline.recorded()).map { $0.method } == ["session.current"])

        let failed = FakeEngine([
            "session.current": [current("Idle")],
            "settings.get": [.success(settings)],
            "session.start": [.failure(.failed("night"))],
        ])
        #expect(await makeControl(failed).start().message == PCMessage.couldNotStart)
    }

    @Test func startAfterDismissingAnErrorLooksAtThePcBeforeStarting() async {
        for (state, message) in [
            ("Ready", PCMessage.alreadyOn),
            ("Starting", PCMessage.alreadyStarting),
            ("LoggedOut", PCMessage.signIn),
            ("Cooldown", PCMessage.stillShuttingDown),
            ("Error", PCMessage.couldNotStart),
            ("Idle", PCMessage.started),
        ] {
            let engine = FakeEngine([
                "session.current": [current("Error"), current(state)],
                "session.dismissError": [.success(.null)],
                "settings.get": [.success(settings)],
                "session.start": [.success(.null)],
            ])
            #expect(await makeControl(engine).start().message == message)
            let methods = (await engine.recorded()).map { $0.method }
            if state == "Idle" {
                #expect(methods == [
                    "session.current", "session.dismissError", "session.current",
                    "settings.get", "session.start",
                ])
            } else {
                #expect(methods == ["session.current", "session.dismissError", "session.current"])
            }
        }

        let failedDismiss = FakeEngine([
            "session.current": [current("Error")],
            "session.dismissError": [.failure(.failed("stuck"))],
        ])
        #expect(await makeControl(failedDismiss).start().message == PCMessage.couldNotStart)

        let offlineDismiss = FakeEngine([
            "session.current": [current("Error")],
            "session.dismissError": [.failure(.notReady)],
        ])
        #expect(await makeControl(offlineDismiss).start().message == PCMessage.notReady)
    }

    @Test func anUnsentStopIsNotReportedAsOff() async {
        let failed = EngineCallResult.success(.object(["snapshot": .object([
            "state": .string("Cooldown"), "error": .string("stopNotSent"),
        ])]))
        let engine = FakeEngine(["session.current": [failed, failed, failed]])
        let control = makeControl(engine)
        #expect(await control.status().message == PCMessage.stopNotSent)
        #expect(await control.stopStep() == .reply(PCReply(PCMessage.stopNotSent)))
        #expect(await control.stopConfirmed(onSince: nil).message == PCMessage.stopNotSent)
    }

    @Test func aStartWaitingForCooldownCanStillBeCancelled() async {
        let waiting = EngineCallResult.success(.object(["snapshot": .object([
            "state": .string("Cooldown"), "startWaits": .bool(true),
        ])]))
        let engine = FakeEngine([
            "session.current": [waiting, waiting, waiting],
            "session.stop": [.success(.null)],
        ])
        let control = makeControl(engine)
        #expect(await control.start().message == PCMessage.alreadyStarting)
        #expect(await control.stopStep() == .ask(onSince: nil))
        #expect(await control.stopConfirmed(onSince: nil).message == PCMessage.stopping)
        #expect(await engine.recorded().last?.method == "session.stop")
    }

    @Test func stopConfirmationIsForTheSessionThatWasShown() async {
        let engine = FakeEngine([
            "session.current": [
                current("Streaming", onSince: "2026-12-26T10:00:00Z"),
                current("Streaming", onSince: "2026-12-26T11:00:00Z"),
            ],
            "session.stop": [.success(.null)],
        ])
        let control = makeControl(engine)
        guard case .ask(let since) = await control.stopStep() else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(await control.stopConfirmed(onSince: since).message == PCMessage.nothingStopped)
        #expect((await engine.recorded()).map { $0.method } == ["session.current", "session.current"])
    }

    @Test func stopAsksOnlyWhenThereIsAPcToTurnOff() async {
        let on = FakeEngine(["session.current": [current("Streaming")]])
        #expect(await makeControl(on).stopStep() == .ask(onSince: nil))
        #expect((await on.recorded()).map { $0.method } == ["session.current"])

        for (state, message) in [
            ("Idle", PCMessage.alreadyOff),
            ("Cooldown", PCMessage.alreadyOff),
            ("LoggedOut", PCMessage.signIn),
        ] {
            let engine = FakeEngine(["session.current": [current(state)]])
            #expect(await makeControl(engine).stopStep() == .reply(PCReply(message)))
            #expect((await engine.recorded()).map { $0.method } == ["session.current"])
        }

        let offline = FakeEngine(["session.current": [.failure(.notReady)]])
        #expect(await makeControl(offline).stopStep() == .reply(PCReply(PCMessage.notReady)))
    }

    @Test func stopWithoutAControlSocketSaysWhatHappened() async {
        let offer = FakeEngine([
            "session.current": [current("Ready", reconnectOffered: true)],
            "session.stop": [.success(.object(["sent": .bool(false)]))],
        ])
        #expect(await makeControl(offer).stopConfirmed(onSince: nil).message == PCMessage.stopNotConnected)

        let connected = FakeEngine([
            "session.current": [current("Streaming", reconnectOffered: false)],
            "session.stop": [.success(.object(["sent": .bool(false)]))],
        ])
        #expect(await makeControl(connected).stopConfirmed(onSince: nil).message == PCMessage.stopNotSent)

        let unknown = FakeEngine([
            "session.current": [current("Ready")],
            "session.stop": [.success(.object(["sent": .bool(false)]))],
        ])
        #expect(await makeControl(unknown).stopConfirmed(onSince: nil).message == PCMessage.stopNotSentUnknown)
    }

    @Test func stopAfterConfirmationStopsOrSaysThePcIsAlreadyOff() async {
        let engine = FakeEngine([
            "session.current": [current("Streaming"), current("Streaming")],
            "session.stop": [.success(.null)],
        ])
        let control = makeControl(engine)
        #expect(await control.stopStep() == .ask(onSince: nil))
        #expect(await control.stopConfirmed(onSince: nil).message == PCMessage.stopping)
        #expect((await engine.recorded()).map { $0.method } == ["session.current", "session.current", "session.stop"])

        let raced = FakeEngine([
            "session.current": [current("Streaming"), current("Idle")],
        ])
        let racedControl = makeControl(raced)
        #expect(await racedControl.stopStep() == .ask(onSince: nil))
        #expect(await racedControl.stopConfirmed(onSince: nil).message == PCMessage.alreadyOff)
        #expect((await raced.recorded()).map { $0.method } == ["session.current", "session.current"])

        let failed = FakeEngine([
            "session.current": [current("KeepAlive")],
            "session.stop": [.failure(.failed("stuck"))],
        ])
        #expect(await makeControl(failed).stopConfirmed(onSince: nil).message == PCMessage.couldNotStop)
    }

    @Test func openStreamBringsBackARunningStream() async {
        let show = ShowFlag(true)
        let engine = FakeEngine(["session.current": [current("Streaming")]])
        #expect(await makeControl(engine, show: show).openStream().message == PCMessage.openingStream)
        #expect((await show.count()) == 1)
        #expect((await engine.recorded()).map { $0.method } == ["session.current"])

        let missing = ShowFlag(false)
        let gone = FakeEngine(["session.current": [current("Streaming")]])
        #expect(await makeControl(gone, show: missing).openStream().message == PCMessage.streamDidNotOpen)
    }

    @Test func openStreamConnectsAReadyOrKeptPc() async {
        for state in ["Ready", "KeepAlive"] {
            let show = ShowFlag(false)
            let engine = FakeEngine([
                "session.current": [current(state)],
                "settings.get": [.success(settings)],
                "session.connect": [.success(.null)],
            ])
            let reply = await makeControl(engine, show: show).openStream()
            #expect(reply.message == PCMessage.openingStream)
            let recorded = await engine.recorded()
            #expect(recorded.map { $0.method } == ["session.current", "settings.get", "session.connect"])
            #expect(recorded[2].payload == .object(["settings": settings]))
        }
    }

    @Test func openStreamRefusesWhenThePcIsNotReady() async {
        for (state, message) in [
            ("Idle", PCMessage.pcOff),
            ("Starting", PCMessage.stillStarting),
            ("Cooldown", PCMessage.pcShuttingDown),
            ("Error", PCMessage.streamDidNotOpen),
            ("LoggedOut", PCMessage.signIn),
        ] {
            let engine = FakeEngine(["session.current": [current(state)]])
            #expect(await makeControl(engine).openStream().message == message)
            #expect((await engine.recorded()).map { $0.method } == ["session.current"])
        }

        let failed = FakeEngine([
            "session.current": [current("Ready")],
            "settings.get": [.success(settings)],
            "session.connect": [.failure(.notReady)],
        ])
        #expect(await makeControl(failed).openStream().message == PCMessage.notReady)

        let refused = FakeEngine([
            "session.current": [current("Ready")],
            "settings.get": [.success(settings)],
            "session.connect": [.failure(.failed("no"))],
        ])
        #expect(await makeControl(refused).openStream().message == PCMessage.streamDidNotOpen)
    }

    @Test func aConnectOrStartStillUnderWayIsReportedAsGoingOn() async {
        let show = ShowFlag(false)
        let connecting = FakeEngine([
            "session.current": [current("Ready")],
            "settings.get": [.success(settings)],
            "session.connect": [.failure(.underWay)],
        ])
        #expect(await makeControl(connecting, show: show).openStream().message ==
            "Opening your stream. It can take a moment.")
        #expect(await show.count() == 0)

        let starting = FakeEngine([
            "session.current": [current("Idle")],
            "settings.get": [.success(settings)],
            "session.start": [.failure(.underWay)],
        ])
        #expect(await makeControl(starting).start().message == PCMessage.started)

        let checking = FakeEngine(["session.current": [.failure(.underWay)]])
        #expect(await makeControl(checking).status().message == PCMessage.notReady)
    }

    @Test func statusUsesTheEngineAnswerOrSaysItCannotCheck() async {
        let off = FakeEngine(["session.current": [current("Idle", left: 312)]])
        #expect(await makeControl(off).status().message == "Your PC is off. 5 hours and 12 minutes left.")

        let streaming = FakeEngine(["session.current": [current("Streaming", left: 0)]])
        #expect(await makeControl(streaming).status().message ==
            "Your PC is on. The stream is open. No plan time left.")

        let offline = FakeEngine(["session.current": [.failure(.notReady)]])
        #expect(await makeControl(offline).status().message == PCMessage.notReady)

        let failed = FakeEngine(["session.current": [.failure(.failed("bad"))]])
        #expect(await makeControl(failed).status().message == PCMessage.problem)
    }

    @Test func statusReadsPlaceInLineTimeLeftAndOnSince() {
        let now = utc(2026, 12, 26, 18, 0)
        let zone = TimeZone(secondsFromGMT: 0)!

        let queued = PCStatus(
            snapshot: .object(["state": .string("Starting"), "queuePosition": .int(3)]),
            plan: .object(["leftMinutes": .int(312)])
        )
        #expect(queued?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is starting. You are number 3 in line. 5 hours and 12 minutes left.")

        let waiting = PCStatus(
            snapshot: .object(["state": .string("Starting"), "queuePosition": .int(-1)]),
            plan: .object(["leftMinutes": .int(46)])
        )
        #expect(waiting?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is starting. Waiting for a free PC. 46 minutes left.")

        let plain = PCStatus(
            snapshot: .object(["state": .string("Booting"), "queuePosition": .int(0)]),
            plan: .null
        )
        #expect(plain?.placeInLine == nil)
        #expect(plain?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is starting. I don't know how much time is left.")

        let streaming = PCStatus(
            snapshot: .object([
                "state": .string("Streaming"),
                "timeLeftMinutes": .int(42),
                "onSince": .string("2026-12-26T15:15:00.1234567+00:00"),
            ]),
            plan: .object(["leftMinutes": .int(8776)])
        )
        #expect(streaming?.minutesLeft == 42)
        #expect(streaming?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is on since 3:15 pm. The stream is open. 42 minutes left.")

        let yesterday = PCStatus(
            snapshot: .object([
                "state": .string("KeepAlive"),
                "onSince": .string("2026-12-25T23:20:00.0000000+00:00"),
            ]),
            plan: .object(["leftMinutes": .int(1)])
        )
        #expect(yesterday?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is on since yesterday at 11:20 pm. It is kept on. 1 minute left.")

        let older = PCStatus(
            snapshot: .object([
                "state": .string("Ready"),
                "onSince": .string("2025-11-03T15:15:00+00:00"),
            ]),
            plan: .object(["leftMinutes": .int(61)])
        )
        #expect(older?.spokenAnswer(now: utc(2025, 11, 6, 10, 0), timeZone: zone) ==
            "Your PC is on since Mon 3 Nov at 3:15 pm. It is ready to connect. 1 hour and 1 minute left.")
    }

    @Test func statusUsesRememberedTimeLeftBeforeThePlan() async {
        let now = utc(2026, 12, 26, 18, 0)
        let zone = TimeZone(secondsFromGMT: 0)!
        let plan: JSONValue = .object(["leftMinutes": .int(300)])
        let snapshot: JSONValue = .object(["state": .string("Ready"), "timeLeftMinutes": .null])
        let remembered = PCStatus(snapshot: snapshot, plan: plan, rememberedMinutes: 180)
        #expect(remembered?.minutesLeft == 180)
        #expect(remembered?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is on. It is ready to connect. 3 hours left.")
        let fresh = PCStatus(
            snapshot: .object(["state": .string("Ready"), "timeLeftMinutes": .int(42)]),
            plan: plan,
            rememberedMinutes: 180
        )
        #expect(fresh?.minutesLeft == 42)
        let signedOut = PCStatus(
            snapshot: .object(["state": .string("LoggedOut")]),
            plan: plan,
            rememberedMinutes: 180
        )
        #expect(signedOut?.minutesLeft == nil)

        let engine = FakeEngine(["session.current": [current("Ready", left: 300)]])
        let control = PCControl(
            call: { method, payload in await engine.call(method, payload) },
            rememberedMinutes: { 180 }
        )
        #expect(await control.status().message == "Your PC is on. It is ready to connect. 3 hours left.")
    }

    @Test func statusWithoutOnSinceStillSaysThePcIsOn() {
        let now = utc(2026, 12, 26, 18, 0)
        let zone = TimeZone(secondsFromGMT: 0)!
        let kept = PCStatus(
            snapshot: .object(["state": .string("KeepAlive")]),
            plan: .object(["leftMinutes": .int(60)])
        )
        #expect(kept?.spokenAnswer(now: now, timeZone: zone) ==
            "Your PC is on. It is kept on. 1 hour left.")

        let problem = PCStatus(snapshot: .object(["state": .string("Error")]), plan: .null)
        #expect(problem?.spokenAnswer(now: now, timeZone: zone) ==
            "\(PCMessage.problem) I don't know how much time is left.")
        let signedOut = PCStatus(snapshot: .object(["state": .string("LoggedOut")]), plan: .null)
        #expect(signedOut?.spokenAnswer(now: now, timeZone: zone) == PCMessage.signIn)
    }

    @Test func widgetWordsFollowTheStateAndTimeLeft() {
        let now = utc(2026, 12, 26, 18, 0)
        let zone = TimeZone(secondsFromGMT: 0)!
        let onSince = utc(2026, 12, 26, 15, 15)

        let starting = SessionSummary(
            state: .starting,
            placeInLine: 3,
            minutesLeft: 312,
            onSince: nil,
            checkedAt: onSince
        )
        #expect(starting.title == "Starting")
        #expect(starting.detail(now: now, timeZone: zone) == "3 in line")
        #expect(starting.leftText == "5h 12m left")
        #expect(starting.checkedText(now: now, timeZone: zone) == "Last checked 3:15 pm")

        let waiting = SessionSummary(state: .starting, placeInLine: -1, checkedAt: onSince)
        #expect(waiting.detail(now: now, timeZone: zone) == "Waiting for a free PC")

        let streaming = SessionSummary(
            state: .streaming,
            placeInLine: nil,
            minutesLeft: 42,
            onSince: onSince,
            checkedAt: onSince
        )
        #expect(streaming.title == "Streaming")
        #expect(streaming.detail(now: now, timeZone: zone) == "On since 3:15 pm")
        #expect(streaming.leftText == "42m left")

        #expect(SessionSummary(state: .off, minutesLeft: 0, checkedAt: onSince).leftText == "No time left")
        #expect(SessionSummary(state: .off, checkedAt: onSince).leftText == nil)
        #expect(SessionSummary(state: .problem, checkedAt: onSince).detail(now: now, timeZone: zone)
            == "Open Antcloud to see what happened")
    }

    @MainActor
    @Test func runtimeBeforeTheAppInstallsItSaysNotReady() async {
        PCIntentRuntime.shared.install(nil)
        #expect(await PCIntentRuntime.shared.start().message == PCMessage.notReady)
        #expect(await PCIntentRuntime.shared.stopStep() == .reply(PCReply(PCMessage.notReady)))
        #expect(await PCIntentRuntime.shared.stopConfirmed(onSince: nil).message == PCMessage.notReady)
        #expect(await PCIntentRuntime.shared.openStream().message == PCMessage.notReady)
        #expect(await PCIntentRuntime.shared.status().message == PCMessage.notReady)
    }
}
