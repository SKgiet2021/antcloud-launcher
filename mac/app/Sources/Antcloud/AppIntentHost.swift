import AntcloudKit
import AppKit
import Foundation
import VegaKit
import WidgetKit

/// Carries Siri's actions over the app's one engine connection and keeps the
/// widget's small summary file up to date.
@MainActor
final class AppIntentHost {
    private let engine: @MainActor () -> EngineProcess?
    private let showStreamHandler: @MainActor () async -> Bool
    private let beforeStreamConnect: @MainActor () -> Void

    private var nextCallId: Int64 = -2
    private var pending: [Int64: CheckedContinuation<EngineCallResult, Never>] = [:]
    private var timeouts: [Int64: Task<Void, Never>] = [:]
    private var handedOver: Set<Int64> = []
    private var snapshotValue: JSONValue?
    private var planValue: JSONValue?
    /// The last time left the engine gave; a start sends none and the plan's own value is from sign-in.
    private var lastTimeLeftMinutes: Int?
    private var lastSummary: SessionSummary?
    private var lastWriteAt: Date?
    private var engineStartedAt: Date?
    private var control: PCControl?

    init(
        engine: @escaping @MainActor () -> EngineProcess?,
        showStream: @escaping @MainActor () async -> Bool,
        beforeStreamConnect: @escaping @MainActor () -> Void
    ) {
        self.engine = engine
        self.showStreamHandler = showStream
        self.beforeStreamConnect = beforeStreamConnect
        let control = PCControl(
            call: { [weak self] method, payload in
                guard let self else { return .failure(.notReady) }
                return await self.callEngine(method, payload)
            },
            showStream: { [weak self] in
                guard let self else { return false }
                return await self.showRunningStream()
            },
            rememberedMinutes: { [weak self] in
                await MainActor.run { self?.lastTimeLeftMinutes }
            }
        )
        self.control = control
        PCIntentRuntime.shared.install(control)
    }

    // MARK: Engine calls

    private func callEngine(_ method: String, _ payload: JSONValue) async -> EngineCallResult {
        if method == "session.connect" {
            beforeStreamConnect()
        }
        let id = nextCallId
        nextCallId -= 1
        let result = await withCheckedContinuation { continuation in
            pending[id] = continuation
            timeouts[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                // A connect or start already handed over is still running, not missing.
                let slow = (method == "session.connect" || method == "session.start")
                    && self.handedOver.contains(id)
                self.finish(id: id, result: .failure(slow ? .underWay : .notReady))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let deadline = Date().addingTimeInterval(10)
                while self.pending[id] != nil {
                    if let engine = self.engine() {
                        if self.waitingForFirstSignIn {
                            try? await Task.sleep(for: .milliseconds(100))
                            continue
                        }
                        self.handedOver.insert(id)
                        engine.callFromApp(id: .int(id), method: method, payload: payload)
                        return
                    }
                    if Date() >= deadline { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                self.finish(id: id, result: .failure(.notReady))
            }
        }
        if method == "session.current", case .success(let value) = result {
            if let plan = value["plan"] { note(plan: plan) }
            if let snapshot = value["snapshot"] { note(snapshot: snapshot) }
        }
        return result
    }

    /// Returns true for answers to the app's own calls, which the page never sees.
    @discardableResult
    func handle(response: NovaResponse) -> Bool {
        guard case .int(let id) = response.id, id < 0 else { return false }
        if let error = response.error {
            let failure: PCControlFailure = error == EngineProcess.offlineError
                ? .notReady
                : .failed(error)
            finish(id: id, result: .failure(failure))
        } else {
            finish(id: id, result: .success(response.result))
        }
        return true
    }

    private func finish(id: Int64, result: EngineCallResult) {
        timeouts.removeValue(forKey: id)?.cancel()
        handedOver.remove(id)
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(returning: result)
    }

    // MARK: Summary for the widget

    func handle(event: NovaEvent) {
        switch event.event {
        case "session.snapshotChanged":
            snapshotValue = event.payload
            note(snapshot: event.payload)
            publish(force: false)
        case "session.planChanged":
            note(plan: event.payload)
            publish(force: false)
        default:
            break
        }
    }

    private func note(snapshot: JSONValue) {
        if snapshot["state"]?.stringValue == "LoggedOut" {
            lastTimeLeftMinutes = nil
        } else if let minutes = snapshot["timeLeftMinutes"]?.intValue {
            lastTimeLeftMinutes = Int(minutes)
        }
    }

    private func note(plan: JSONValue) {
        let next = plan == .null ? nil : plan
        if next != planValue { lastTimeLeftMinutes = nil }
        planValue = next
    }

    func engineDidStart() {
        engineStartedAt = Date()
        Task { @MainActor [weak self] in
            await self?.refresh(force: true)
        }
    }

    /// A freshly started app signs in through the page; give that moment to
    /// finish before saying the person is signed out.
    private var waitingForFirstSignIn: Bool {
        guard let engineStartedAt, Date().timeIntervalSince(engineStartedAt) < 3 else { return false }
        guard let snapshotValue, let state = snapshotValue["state"]?.stringValue else { return true }
        return state == "LoggedOut"
    }

    func refresh(force: Bool = true) async {
        guard case .success(let value) = await callEngine("session.current", .null),
              let snapshot = value["snapshot"]
        else { return }
        snapshotValue = snapshot
        if let plan = value["plan"] { planValue = plan == .null ? nil : plan }
        publish(force: force)
    }

    private func publish(force: Bool) {
        guard let snapshotValue,
              let status = PCStatus(snapshot: snapshotValue, plan: planValue, rememberedMinutes: lastTimeLeftMinutes)
        else { return }
        let now = Date()
        let summary = status.summary(checkedAt: now)
        if !force, let lastSummary,
           lastSummary.sameMeaning(as: summary),
           now.timeIntervalSince(lastWriteAt ?? .distantPast) < 60 {
            return
        }
        lastSummary = summary
        lastWriteAt = now
        _ = SummaryFile.write(summary)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Stream window

    private func showRunningStream() async -> Bool {
        let visible = StreamProcess.mainStream()?.activationPolicy == .regular
        _ = await showStreamHandler()
        return visible
    }

    func tearDown() {
        PCIntentRuntime.shared.install(nil)
        for task in timeouts.values { task.cancel() }
        timeouts.removeAll()
        handedOver.removeAll()
        let waiting = Array(pending.values)
        pending.removeAll()
        for continuation in waiting {
            continuation.resume(returning: .failure(.notReady))
        }
    }
}
