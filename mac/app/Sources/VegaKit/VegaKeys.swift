import Darwin
import Foundation

/// A problem with a sentence the person can read, on the page and in messages.
public struct VegaFailure: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// One key for each service and its address, kept in the login Keychain.
///
/// Everything goes through `/usr/bin/security` on purpose. A key stored with the
/// Keychain API belongs to the app's code signature, and an app without an Apple
/// Developer certificate gets a new ad-hoc signature with every update. macOS
/// would then ask for the Mac password again after each update. Entries made by
/// the `security` tool are trusted through the person's login, so they keep
/// working across updates.
///
/// The key itself never appears in the process arguments: saving goes through
/// `security -i`, with the command on standard input and the key as hex.
public struct VegaKeys: Sendable {
    /// What the tool printed and how it ended.
    public struct Outcome: Sendable, Equatable {
        public var status: Int32
        public var output: Data
        public var error: Data

        public init(status: Int32, output: Data = Data(), error: Data = Data()) {
            self.status = status
            self.output = output
            self.error = error
        }
    }

    /// Runs `/usr/bin/security` with these arguments and optional standard input.
    public typealias Runner = @Sendable (_ arguments: [String], _ input: String?) async throws -> Outcome

    public static let defaultService = "Antcloud Vega"
    public static let addressProblem = "The address must begin with https://"
    public static let keyProblem = "A key must be 8 to 512 characters long, with only letters, numbers and symbols, and no spaces."
    public static let idProblem = "A service id can only have lowercase letters, numbers and dashes."
    static let didNotAnswer = "The Mac's keychain did not answer. Try again."

    /// How long the security tool may run. Reading a key can show macOS's question to the owner.
    struct Limits: Sendable {
        var plain: Duration = .seconds(20)
        var prompt: Duration = .seconds(90)
    }

    public let service: String
    private let runner: Runner

    public init(service: String = VegaKeys.defaultService, runner: Runner? = nil) {
        self.service = service
        self.runner = runner ?? { arguments, input in
            try await VegaKeys.runSecurity(arguments, input)
        }
    }

    /// For tests: the tool and its time limits are replaceable.
    init(service: String = VegaKeys.defaultService, tool: URL, limits: Limits = Limits()) {
        self.service = service
        self.runner = { arguments, input in
            try await VegaKeys.runSecurity(arguments, input, tool: tool, limits: limits)
        }
    }

    // MARK: Keys

    /// Saves the key for this service and the host of its address.
    public func save(_ key: String, id: String, address: String) async throws {
        try VegaKeys.check(id: id)
        if let problem = VegaKeys.problem(with: key) { throw VegaFailure(problem) }
        guard let base = ServiceAddress(address) else { throw VegaFailure(VegaKeys.addressProblem) }
        let account = VegaKeys.account(id: id, host: base.host)
        let hex = key.utf8.map { String(format: "%02X", Int($0)) }.joined()
        let command = "add-generic-password -U -a \(VegaKeys.quote(account)) -s \(VegaKeys.quote(service)) -X \(hex)\n"
        let outcome = try await run(["-i"], input: command)
        guard outcome.status == 0 else { throw VegaFailure("The key could not be saved in the Keychain.") }
    }

    /// The saved key for this service and the host of its address, or nil when there is none.
    public func key(id: String, address: String) async throws -> String? {
        try VegaKeys.check(id: id)
        guard let base = ServiceAddress(address) else { return nil }
        let account = VegaKeys.account(id: id, host: base.host)
        let outcome = try await run(["find-generic-password", "-a", account, "-s", service, "-w"], input: nil)
        if outcome.status == VegaKeys.notFound { return nil }
        guard outcome.status == 0 else { throw VegaFailure("The key could not be read from the Keychain.") }
        let found = String(decoding: outcome.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !found.isEmpty else { return nil }
        // For anything but printable ASCII the tool prints hex; such a value is not a key we saved.
        if let problem = VegaKeys.problem(with: found) { throw VegaFailure(problem) }
        return found
    }

    /// Whether a usable key is saved for this service and the host of its address.
    public func has(id: String, address: String) async -> Bool {
        (try? await key(id: id, address: address)) != nil
    }

    /// Removes the key for this service and the host of its address. A missing key is fine.
    public func remove(id: String, address: String) async throws {
        try VegaKeys.check(id: id)
        guard let base = ServiceAddress(address) else { return }
        let account = VegaKeys.account(id: id, host: base.host)
        let outcome = try await run(["delete-generic-password", "-a", account, "-s", service], input: nil)
        if outcome.status == 0 || outcome.status == VegaKeys.notFound { return }
        throw VegaFailure("The key could not be removed from the Keychain.")
    }

    // MARK: Rules

    /// A clear sentence when this is not a key we can keep, or nil when it is fine.
    public static func problem(with key: String) -> String? {
        guard (8...512).contains(key.count) else { return keyProblem }
        for scalar in key.unicodeScalars {
            guard scalar.isASCII, scalar.value >= 33, scalar.value <= 126 else { return keyProblem }
        }
        return nil
    }

    /// Whether this id is one we accept for a service: 1 to 40 lowercase letters, numbers or dashes.
    public static func isValidID(_ id: String) -> Bool {
        guard (1...40).contains(id.count) else { return false }
        for scalar in id.unicodeScalars {
            let lower = scalar.value >= 97 && scalar.value <= 122
            let digit = scalar.value >= 48 && scalar.value <= 57
            guard lower || digit || scalar.value == 45 else { return false }
        }
        return true
    }

    private static func check(id: String) throws {
        guard isValidID(id) else { throw VegaFailure(idProblem) }
    }

    /// `<id>@<host>`; the host is part of the account, so a new address never gets the old key.
    public static func account(id: String, host: String) -> String {
        "\(id)@\(host)"
    }

    private static let notFound: Int32 = 44

    private func run(_ arguments: [String], input: String?) async throws -> Outcome {
        do {
            return try await runner(arguments, input)
        } catch let failure as VegaFailure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw VegaFailure(Self.didNotAnswer)
        }
    }

    // MARK: The security tool

    /// Quotes a value for the interactive command line, which reads shell-like words.
    private static func quote(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Reading a key may show macOS's question to the owner; everything else gets the short limit.
    static func timeLimit(for arguments: [String], _ limits: Limits = Limits()) -> Duration {
        if arguments.first == "find-generic-password", arguments.contains("-w") { return limits.prompt }
        return limits.plain
    }

    private static func runSecurity(_ arguments: [String], _ input: String?) async throws -> Outcome {
        try await runSecurity(arguments, input, tool: URL(fileURLWithPath: "/usr/bin/security"), limits: Limits())
    }

    static func runSecurity(_ arguments: [String], _ input: String?, tool: URL, limits: Limits) async throws -> Outcome {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        var inPipe: Pipe?
        if input != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            inPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        let exit = ExitWaiter()
        process.terminationHandler = { _ in exit.finish() }
        let out = PipeReader(outPipe.fileHandleForReading)
        let err = PipeReader(errPipe.fileHandleForReading)
        let running = RunningTool(process)
        try process.run()
        // Close this side's writing ends so both readers see the end of the output.
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        if let input, let inPipe {
            if let data = input.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
        }
        if Task.isCancelled { running.stop() }
        let limit = timeLimit(for: arguments, limits)
        let timedOut = await withTaskCancellationHandler {
            await withTaskGroup(of: Bool?.self) { group in
                group.addTask {
                    await exit.wait()
                    return false
                }
                group.addTask {
                    do { try await Task.sleep(for: limit) } catch { return nil }
                    if Task.isCancelled { return nil }
                    guard running.isRunning else { return false }
                    running.stop()
                    return true
                }
                var out: Bool?
                for await result in group {
                    guard let result else { continue }
                    out = result
                    group.cancelAll()
                    break
                }
                return out ?? false
            }
        } onCancel: {
            running.stop()
        }
        let output = await out.finish()
        let error = await err.finish()
        await exit.wait()
        if Task.isCancelled { throw CancellationError() }
        if timedOut { throw VegaFailure(didNotAnswer) }
        return Outcome(status: process.terminationStatus, output: output, error: error)
    }
}

/// Resumes once when the process ends.
private final class ExitWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var waiter: CheckedContinuation<Void, Never>?

    func finish() {
        let resume: CheckedContinuation<Void, Never>? = lock.withLock {
            guard !done else { return nil }
            done = true
            let waiter = self.waiter
            self.waiter = nil
            return waiter
        }
        resume?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready: Bool = lock.withLock {
                if done { return true }
                waiter = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }
}

/// Collects a pipe's output away from any thread of Swift's cooperative pool.
private final class PipeReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var closed = false
    private var waiter: CheckedContinuation<Data, Never>?

    init(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] pipe in
            let chunk = pipe.availableData
            if chunk.isEmpty {
                pipe.readabilityHandler = nil
                self?.close()
            } else {
                self?.append(chunk)
            }
        }
    }

    private func append(_ chunk: Data) {
        lock.withLock { if !closed { buffer.append(chunk) } }
    }

    private func close() {
        let resume: CheckedContinuation<Data, Never>? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            let waiter = self.waiter
            self.waiter = nil
            return waiter
        }
        guard let resume else { return }
        resume.resume(returning: lock.withLock { buffer })
    }

    func finish() async -> Data {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            let ready: Data? = lock.withLock {
                if closed { return buffer }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

/// Stops a running tool: a polite end first, then a hard one shortly after.
private final class RunningTool: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var stopped = false

    init(_ process: Process) { self.process = process }

    var isRunning: Bool { lock.withLock { process.isRunning } }

    func stop() {
        let pid: Int32? = lock.withLock {
            guard !stopped, process.isRunning else { return nil }
            stopped = true
            return process.processIdentifier
        }
        guard let pid else { return }
        process.terminate()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) { [self] in
            if lock.withLock({ process.isRunning }) { kill(pid, SIGKILL) }
        }
    }
}
