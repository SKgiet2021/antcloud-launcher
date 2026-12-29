import Foundation
import os

public enum EngineProcessError: LocalizedError, Equatable, Sendable {
    case alreadyStarted
    case startFailed(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyStarted: "It is already running."
        case .startFailed(let reason): reason
        }
    }
}

/// Runs the hidden engine as a child process and speaks the line-delimited
/// JSON protocol over its stdin/stdout.
///
/// All mutable state is confined to a private serial queue. I/O (launching,
/// reading up to 10 MB lines, draining stderr, writing protocol lines, and
/// waiting for shutdown stages) happens off the main thread. Delegate
/// callbacks are delivered on the main queue.
public final class EngineProcess: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var executableURL: URL
        public var arguments: [String]
        public var environment: [String: String]?
        public var maxLineBytes: Int
        public var gracefulShutdownTimeout: TimeInterval
        public var sigtermTimeout: TimeInterval
        /// How long the engine may be silent before it is asked for a sign of
        /// life, and then again until it counts as hung.
        public var patience: TimeInterval

        public init(
            executableURL: URL,
            arguments: [String] = [],
            environment: [String: String]? = nil,
            maxLineBytes: Int = LineFramer.defaultMaxLineBytes,
            gracefulShutdownTimeout: TimeInterval = 8,
            sigtermTimeout: TimeInterval = 2,
            patience: TimeInterval = 10
        ) {
            self.executableURL = executableURL
            self.arguments = arguments
            self.environment = environment
            self.maxLineBytes = maxLineBytes
            self.gracefulShutdownTimeout = gracefulShutdownTimeout
            self.sigtermTimeout = sigtermTimeout
            self.patience = patience
        }
    }

    public enum Termination: Sendable, Equatable {
        /// The engine exited without a shutdown request.
        case unexpected(code: Int32?)
        /// The engine exited after `shutdown()` began.
        case requested(code: Int32?)
    }

    public static let offlineError = "offline"
    public static let tooLongError = "tooLong"

    private enum Phase {
        case idle
        case running
        case shuttingDown
        case terminated
    }

    private struct PendingCall {
        let key: String
        let id: JSONValue
    }

    private static let ignoreSIGPIPE: Void = {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }()

    private let configuration: Configuration
    private let onEnvelope: (@Sendable (BridgeEnvelope) -> Void)?
    private let onTermination: (@Sendable (Termination) -> Void)?
    private let onSilence: (@Sendable (Bool) -> Void)?
    private let stateQueue = DispatchQueue(label: "com.antcloud-clone.engine.state")
    private let writeQueue = DispatchQueue(label: "com.antcloud-clone.engine.write")
    private let logger = Logger(subsystem: "com.antcloud-clone.app", category: "engine")

    // State confined to stateQueue.
    private var phase: Phase = .idle
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var lineFramer: LineFramer
    private var stderrFramer: LineFramer
    private var pending: [PendingCall] = []
    private var shutdownCompletions: [@Sendable () -> Void] = []
    private var shutdownGeneration = 0
    private var sigtermSent = false
    private var sigkillSent = false
    private var stdoutEnded = false
    private var exit: (status: Int32, wasSignaled: Bool)?
    private var linesHeard = 0
    private var keepsWatch = false
    private var isWatching = false
    private var silentChecks = 0
    private var isSilent = false

    /// Cheap, changes nothing, and the engine leaves it out of its log.
    private static let signOfLife = NovaCall(id: .int(-1), method: "link.status")

    /// - Parameter onSilence: Called with true when the engine no longer answers
    ///   anything, now and then again for as long as that lasts, and with false
    ///   when it answers again.
    public init(
        configuration: Configuration,
        onEnvelope: (@Sendable (BridgeEnvelope) -> Void)? = nil,
        onTermination: (@Sendable (Termination) -> Void)? = nil,
        onSilence: (@Sendable (Bool) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.onEnvelope = onEnvelope
        self.onTermination = onTermination
        self.onSilence = onSilence
        self.lineFramer = LineFramer(maxLineBytes: configuration.maxLineBytes)
        self.stderrFramer = LineFramer(maxLineBytes: max(64 * 1024, configuration.maxLineBytes))
    }

    public var offlineError: String { Self.offlineError }

    // MARK: Start

    public func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: EngineProcessError.startFailed("released"))
                    return
                }
                do {
                    try self.startLocked()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func startLocked() throws {
        _ = Self.ignoreSIGPIPE
        guard phase == .idle else {
            throw EngineProcessError.alreadyStarted
        }

        let process = Process()
        process.executableURL = configuration.executableURL
        process.arguments = configuration.arguments
        process.environment = EngineEnvironment.filter(
            ProcessInfo.processInfo.environment,
            adding: configuration.environment ?? [:]
        )

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading
        let inHandle = stdinPipe.fileHandleForWriting

        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let wasSignaled = finished.terminationReason == .uncaughtSignal
            guard let self else { return }
            self.stateQueue.async {
                self.handleProcessExit(status: status, wasSignaled: wasSignaled)
            }
        }

        outHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                self.stateQueue.async { self.handleStdoutEOF() }
            } else {
                self.stateQueue.async { self.handleStdoutData(data) }
            }
        }

        errHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                self.stateQueue.async { self.flushStderr() }
            } else {
                self.stateQueue.async { self.handleStderrData(data) }
            }
        }

        self.process = process
        self.stdinHandle = inHandle
        self.stdoutHandle = outHandle
        self.stderrHandle = errHandle

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            self.process = nil
            self.stdinHandle = nil
            self.stdoutHandle = nil
            self.stderrHandle = nil
            throw EngineProcessError.startFailed(error.localizedDescription)
        }
        phase = .running
    }

    // MARK: Sending

    /// Sends a protocol envelope to the engine. Ignored when not running.
    public func send(_ envelope: BridgeEnvelope) throws {
        let data = try BridgeCodec.encodeLine(envelope)
        stateQueue.async { [weak self] in
            guard let self, self.phase == .running else { return }
            self.writeLocked(data)
        }
    }

    /// Forwards a page call to the engine and remembers its id so it can be
    /// failed with `offline` if the engine disappears. Every call is answered:
    /// the engine skips a line that is too long without a word.
    public func callFromPage(id: JSONValue, method: String, payload: JSONValue) {
        call(id: id, method: method, payload: payload)
    }

    /// The same call on behalf of the app itself, with an id the page never uses.
    public func callFromApp(id: JSONValue, method: String, payload: JSONValue) {
        call(id: id, method: method, payload: payload)
    }

    private func call(id: JSONValue, method: String, payload: JSONValue) {
        let request = NovaCall(id: id, method: method, payload: payload)
        guard let data = try? BridgeCodec.encodeLine(.call(request)), data.count <= configuration.maxLineBytes else {
            emit(.response(NovaResponse(id: id, error: Self.tooLongError)))
            return
        }
        stateQueue.async { [weak self] in
            guard let self else { return }
            guard self.phase == .running else {
                self.emit(.response(NovaResponse(id: id, result: .null, error: Self.offlineError)))
                return
            }
            self.pending.append(PendingCall(key: id.identifierKey, id: id))
            self.writeLocked(data)
            self.watchLocked()
        }
    }

    private func writeLocked(_ data: Data) {
        guard let handle = stdinHandle else { return }
        let logger = self.logger
        writeQueue.async {
            do {
                try handle.write(contentsOf: data)
            } catch {
                logger.error("engine write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Reading

    private func handleStdoutData(_ data: Data) {
        guard phase != .terminated else { return }
        let skipped = lineFramer.skippedLines
        for line in lineFramer.append(data) {
            handleLine(line)
        }
        if lineFramer.skippedLines > skipped {
            logger.error("engine stdout line exceeded limit")
        }
    }

    private func handleStdoutEOF() {
        stdoutEnded = true
        guard phase != .terminated else { return }
        if let last = lineFramer.finish() {
            handleLine(last)
        }
        if exit != nil { finishExitLocked() }
    }

    private func handleLine(_ line: Data) {
        linesHeard += 1
        endSilenceLocked()
        do {
            let envelope = try BridgeCodec.decode(line)
            switch envelope {
            case .response(let response) where response.id == Self.signOfLife.id:
                break
            case .response(let response):
                let key = response.id.identifierKey
                if let index = pending.firstIndex(where: { $0.key == key }) {
                    pending.remove(at: index)
                }
                emit(envelope)
            case .event, .hostCall:
                emit(envelope)
            case .call, .hostResponse:
                logger.debug("ignoring unexpected engine envelope")
            }
        } catch {
            logger.error("engine sent malformed line (\(line.count) bytes)")
        }
    }

    private func handleStderrData(_ data: Data) {
        for line in stderrFramer.append(data) {
            logStderrLine(line)
        }
    }

    private func flushStderr() {
        if let last = stderrFramer.finish() {
            logStderrLine(last)
        }
    }

    private func logStderrLine(_ line: Data) {
        let text = String(decoding: line, as: UTF8.self)
        logger.error("engine: \(text, privacy: .private)")
    }

    // MARK: Signs of life

    /// While the PC is on, a hung engine matters even when nobody clicks anything.
    public func keepWatch(_ on: Bool) {
        stateQueue.async { [weak self] in
            self?.keepsWatch = on
            self?.watchLocked()
        }
    }

    private func watchLocked() {
        guard !isWatching, phase == .running, keepsWatch || !pending.isEmpty else { return }
        isWatching = true
        let before = linesHeard
        stateQueue.asyncAfter(deadline: .now() + configuration.patience) { [weak self] in
            self?.checkLocked(linesBefore: before)
        }
    }

    /// The engine works on calls side by side, so a slow one does not keep it from
    /// answering another. Before its first line it may be waiting for the person,
    /// who has to allow it the Keychain.
    private func checkLocked(linesBefore: Int) {
        isWatching = false
        guard phase == .running else { return }
        if linesHeard == linesBefore, linesHeard > 0, keepsWatch || !pending.isEmpty {
            silentChecks += 1
        } else {
            silentChecks = 0
        }
        if silentChecks == 1, let question = try? BridgeCodec.encodeLine(.call(Self.signOfLife)) {
            writeLocked(question)
        } else if silentChecks % 6 == 2 {
            logger.error("engine answers nothing")
            reportLocked(silent: true)
        }
        watchLocked()
    }

    /// Nobody waits any longer for an engine that ends, and the next one is well.
    private func endSilenceLocked() {
        if isSilent { reportLocked(silent: false) }
    }

    private func reportLocked(silent: Bool) {
        isSilent = silent
        guard let onSilence else { return }
        DispatchQueue.main.async { onSilence(silent) }
    }

    // MARK: Termination

    /// The exit can be known before the last lines were read, and they may hold an answer. Something the engine
    /// started may keep its output open, so the wait for the end is short.
    private func handleProcessExit(status: Int32, wasSignaled: Bool) {
        guard phase != .terminated, exit == nil else { return }
        exit = (status, wasSignaled)
        guard !stdoutEnded else { return finishExitLocked() }
        stateQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.finishExitLocked() }
    }

    private func finishExitLocked() {
        guard phase != .terminated, let (status, wasSignaled) = exit else { return }
        let wasUnexpected = phase == .running || phase == .idle
        phase = .terminated
        endSilenceLocked()

        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        flushStderr()
        if let last = lineFramer.finish() {
            handleLine(last)
        }
        if let handle = stdinHandle {
            try? handle.close()
        }
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        process = nil

        if wasUnexpected {
            let waiting = pending
            pending.removeAll()
            for call in waiting {
                emit(.response(NovaResponse(id: call.id, result: .null, error: Self.offlineError)))
            }
            if let onTermination {
                DispatchQueue.main.async {
                    onTermination(.unexpected(code: wasSignaled ? nil : status))
                }
            }
        } else {
            pending.removeAll()
            if let onTermination {
                DispatchQueue.main.async {
                    onTermination(.requested(code: wasSignaled ? nil : status))
                }
            }
        }

        let completions = shutdownCompletions
        shutdownCompletions.removeAll()
        if !completions.isEmpty {
            DispatchQueue.main.async {
                for completion in completions { completion() }
            }
        }
    }

    private func emit(_ envelope: BridgeEnvelope) {
        guard let onEnvelope else { return }
        DispatchQueue.main.async {
            onEnvelope(envelope)
        }
    }

    // MARK: Shutdown

    /// Closes stdin, waits for the engine to exit, then escalates to SIGTERM
    /// after `graceful` (`gracefulShutdownTimeout`) and SIGKILL after
    /// `sigtermTimeout`. Always completes: quitting must never wait for ever.
    public func shutdown(graceful: TimeInterval? = nil, completion: (@Sendable () -> Void)? = nil) {
        stateQueue.async { [weak self] in
            guard let self else {
                if let completion { DispatchQueue.main.async { completion() } }
                return
            }
            self.shutdownLocked(graceful: graceful, completion: completion)
        }
    }

    public func shutdown() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            shutdown {
                continuation.resume()
            }
        }
    }

    private func shutdownLocked(graceful: TimeInterval?, completion: (@Sendable () -> Void)?) {
        if let completion {
            shutdownCompletions.append(completion)
        }
        switch phase {
        case .terminated:
            finishShutdownLocked()
        case .idle:
            phase = .terminated
            finishShutdownLocked()
        case .shuttingDown:
            break
        case .running:
            phase = .shuttingDown
            endSilenceLocked()
            shutdownGeneration += 1
            let generation = shutdownGeneration
            closeStdinLocked()
            let graceful = graceful ?? configuration.gracefulShutdownTimeout
            stateQueue.asyncAfter(deadline: .now() + graceful) { [weak self] in
                self?.escalateToSIGTERMLocked(generation: generation)
            }
        }
    }

    private func closeStdinLocked() {
        guard let handle = stdinHandle else { return }
        stdinHandle = nil
        writeQueue.async {
            try? handle.close()
        }
    }

    private func escalateToSIGTERMLocked(generation: Int) {
        guard phase == .shuttingDown, generation == shutdownGeneration, !sigtermSent else { return }
        guard let process, process.isRunning else { return }
        sigtermSent = true
        process.terminate()
        logger.info("engine did not exit after stdin close; sent SIGTERM")
        let sigtermTimeout = configuration.sigtermTimeout
        stateQueue.asyncAfter(deadline: .now() + sigtermTimeout) { [weak self] in
            self?.escalateToSIGKILLLocked(generation: generation)
        }
    }

    private func escalateToSIGKILLLocked(generation: Int) {
        guard phase == .shuttingDown, generation == shutdownGeneration, !sigkillSent else { return }
        guard let process, process.isRunning else { return }
        sigkillSent = true
        _ = Darwin.kill(process.processIdentifier, SIGKILL)
        logger.error("engine did not exit after SIGTERM; sent SIGKILL")
        stateQueue.asyncAfter(deadline: .now() + configuration.sigtermTimeout) { [weak self] in
            self?.finishShutdownLocked()
        }
    }

    private func finishShutdownLocked() {
        let completions = shutdownCompletions
        shutdownCompletions.removeAll()
        guard !completions.isEmpty else { return }
        DispatchQueue.main.async {
            for completion in completions { completion() }
        }
    }
}
