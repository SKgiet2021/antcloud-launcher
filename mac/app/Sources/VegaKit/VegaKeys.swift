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

    public let service: String
    private let runner: Runner

    public init(service: String = VegaKeys.defaultService, runner: Runner? = nil) {
        self.service = service
        self.runner = runner ?? VegaKeys.runSecurity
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
        } catch {
            throw VegaFailure("The Keychain did not answer. Try again.")
        }
    }

    // MARK: The security tool

    /// Quotes a value for the interactive command line, which reads shell-like words.
    private static func quote(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func runSecurity(_ arguments: [String], _ input: String?) async throws -> Outcome {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runSecurityNow(arguments, input) })
            }
        }
    }

    private static func runSecurityNow(_ arguments: [String], _ input: String?) throws -> Outcome {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        tool.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        tool.standardOutput = outPipe
        tool.standardError = errPipe
        if let input {
            let inPipe = Pipe()
            tool.standardInput = inPipe
            try tool.run()
            if let data = input.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
        } else {
            tool.standardInput = FileHandle.nullDevice
            try tool.run()
        }
        let output = outPipe.fileHandleForReading.readDataToEndOfFile()
        let error = errPipe.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        return Outcome(status: tool.terminationStatus, output: output, error: error)
    }
}
