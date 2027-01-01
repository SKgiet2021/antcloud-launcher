import Darwin
import Foundation
import Testing
@testable import VegaKit

/// Pretends to be `/usr/bin/security`: keeps entries in memory, reads the
/// interactive command line and records every call so tests can inspect it.
final class VegaKeychainDouble: @unchecked Sendable {
    struct Call: Sendable, Equatable {
        let arguments: [String]
        let input: String?
    }

    private let lock = NSLock()
    private var calls: [Call] = []
    private var storage: [String: String] = [:]
    var failureStatus: Int32?

    func run(_ arguments: [String], _ input: String?) async throws -> VegaKeys.Outcome {
        perform(arguments, input)
    }

    private func perform(_ arguments: [String], _ input: String?) -> VegaKeys.Outcome {
        lock.lock()
        defer { lock.unlock() }
        calls.append(Call(arguments: arguments, input: input))
        if let failureStatus { return VegaKeys.Outcome(status: failureStatus) }
        guard let verb = arguments.first else { return VegaKeys.Outcome(status: 1) }
        switch verb {
        case "-i":
            guard let input else { return VegaKeys.Outcome(status: 1) }
            let words = VegaKeychainDouble.words(input)
            guard words.first == "add-generic-password",
                  let account = VegaKeychainDouble.value(of: "-a", in: words),
                  let service = VegaKeychainDouble.value(of: "-s", in: words),
                  let hex = VegaKeychainDouble.value(of: "-X", in: words),
                  let bytes = VegaKeychainDouble.bytes(fromHex: hex)
            else { return VegaKeys.Outcome(status: 1) }
            storage["\(account)|\(service)"] = String(decoding: bytes, as: UTF8.self)
            return VegaKeys.Outcome(status: 0)
        case "find-generic-password":
            guard let account = VegaKeychainDouble.value(of: "-a", in: arguments),
                  let service = VegaKeychainDouble.value(of: "-s", in: arguments)
            else { return VegaKeys.Outcome(status: 1) }
            if let stored = storage["\(account)|\(service)"] {
                return VegaKeys.Outcome(status: 0, output: Data((stored + "\n").utf8))
            }
            return VegaKeys.Outcome(status: 44)
        case "delete-generic-password":
            guard let account = VegaKeychainDouble.value(of: "-a", in: arguments),
                  let service = VegaKeychainDouble.value(of: "-s", in: arguments)
            else { return VegaKeys.Outcome(status: 1) }
            if storage.removeValue(forKey: "\(account)|\(service)") != nil { return VegaKeys.Outcome(status: 0) }
            return VegaKeys.Outcome(status: 44)
        default:
            return VegaKeys.Outcome(status: 1)
        }
    }

    func recorded() -> [Call] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func seed(account: String, service: String, value: String) {
        lock.lock()
        storage["\(account)|\(service)"] = value
        lock.unlock()
    }

    func stored(account: String, service: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage["\(account)|\(service)"]
    }

    /// Splits a command line the way the security tool does: quotes hold a word together.
    static func words(_ line: String) -> [String] {
        var out: [String] = [], current = "", quoted = false, escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" && quoted {
                escaped = true
                continue
            }
            if character == "\"" {
                quoted.toggle()
                continue
            }
            if (character == " " || character == "\n" || character == "\t") && !quoted {
                if !current.isEmpty {
                    out.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    static func value(of flag: String, in words: [String]) -> String? {
        guard let index = words.firstIndex(of: flag), words.indices.contains(index + 1) else { return nil }
        return words[index + 1]
    }

    static func bytes(fromHex hex: String) -> [UInt8]? {
        let characters = Array(hex)
        guard !characters.isEmpty, characters.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = 0
        while index < characters.count {
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { return nil }
            bytes.append(byte)
            index += 2
        }
        return bytes
    }
}

extension VegaKeychainDouble {
    func keys(service: String) -> VegaKeys {
        VegaKeys(service: service, runner: { [self] arguments, input in
            try await run(arguments, input)
        })
    }
}

@Suite("Vega keys")
struct VegaKeysTests {
    private let searchAddress = "https://api.search.tinyfish.ai"

    private func testService() -> String { "Antcloud Vega Test \(UUID().uuidString)" }

    @Test func savesThroughInteractiveSecurityWithoutTheKeyInArguments() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        let secret = "sk-test-0123456789abcdef"
        try await keys.save(secret, id: "brain", address: "https://api.openai.com/v1")

        let calls = store.recorded()
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.arguments == ["-i"])
        #expect(!call.arguments.joined(separator: " ").contains(secret))
        let input = try #require(call.input)
        #expect(!input.contains(secret))
        #expect(input.hasPrefix("add-generic-password -U -a \"brain@api.openai.com\" -s \"\(service)\" -X "))
        let hex = secret.utf8.map { String(format: "%02X", Int($0)) }.joined()
        #expect(input.contains(hex))

        let read = try await keys.key(id: "brain", address: "https://api.openai.com/v1")
        #expect(read == secret)
        let present = await keys.has(id: "brain", address: "https://api.openai.com/v1")
        #expect(present)

        let readCall = try #require(store.recorded().last)
        #expect(readCall.arguments == ["find-generic-password", "-a", "brain@api.openai.com", "-s", service, "-w"])
        #expect(readCall.input == nil)
    }

    @Test func aKeyBelongsToOneHost() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        let first = "sk-openai-12345678", second = "sk-anthropic-87654321"
        try await keys.save(first, id: "brain", address: "https://api.openai.com/v1")

        let elsewhere = try await keys.key(id: "brain", address: "https://api.anthropic.com/v1")
        #expect(elsewhere == nil)
        let elsewherePresent = await keys.has(id: "brain", address: "https://api.anthropic.com/v1")
        #expect(!elsewherePresent)

        try await keys.save(second, id: "brain", address: "https://api.anthropic.com/v1/")
        let one = try await keys.key(id: "brain", address: "https://api.openai.com/v1")
        let two = try await keys.key(id: "brain", address: "https://api.anthropic.com/v1")
        #expect(one == first && two == second)

        try await keys.save("sk-local-12345678", id: "brain", address: "http://localhost:11434/v1")
        let local = try await keys.key(id: "brain", address: "http://localhost:11434/v1")
        #expect(local == "sk-local-12345678")
        #expect(store.stored(account: "brain@localhost:11434", service: service) == "sk-local-12345678")
        #expect(store.stored(account: "brain@api.openai.com", service: service) == first)
    }

    @Test func refusesKeysThatAreNotSafeToKeep() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        let address = "https://api.openai.com/v1"
        let bad = [
            "short",
            "has space 123",
            "pässwörd123",
            "tab\there12",
            "line\nbreak12",
            String(repeating: "a", count: 513),
            "",
        ]
        for value in bad {
            do {
                try await keys.save(value, id: "brain", address: address)
                Issue.record("accepted a key that is not safe: \(value)")
            } catch let failure as VegaFailure {
                #expect(failure.message == VegaKeys.keyProblem)
            }
        }
        #expect(store.recorded().isEmpty)

        try await keys.save("12345678", id: "voice", address: address)
        let longest = String(repeating: "k", count: 512)
        try await keys.save(longest, id: "search", address: searchAddress)
        let read = try await keys.key(id: "search", address: searchAddress)
        #expect(read == longest)
    }

    @Test func refusesIdsThatAreNotAllowed() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        let address = "https://api.openai.com/v1"
        let bad = ["", "Brain", "has space", "under_score", "a/b", "é", String(repeating: "a", count: 41)]
        for id in bad {
            do {
                try await keys.save("sk-test-12345678", id: id, address: address)
                Issue.record("saved a key for id \(id)")
            } catch let failure as VegaFailure {
                #expect(failure.message == VegaKeys.idProblem)
            }
            do {
                _ = try await keys.key(id: id, address: address)
                Issue.record("read a key for id \(id)")
            } catch let failure as VegaFailure {
                #expect(failure.message == VegaKeys.idProblem)
            }
            do {
                try await keys.remove(id: id, address: address)
                Issue.record("removed a key for id \(id)")
            } catch let failure as VegaFailure {
                #expect(failure.message == VegaKeys.idProblem)
            }
        }
        #expect(store.recorded().isEmpty)
        // Short and long allowed ids work.
        try await keys.save("sk-test-12345678", id: "a", address: address)
        let longID = String(repeating: "a-1", count: 13) + "z"
        try await keys.save("sk-test-12345678", id: longID, address: address)
        let short = await keys.has(id: "a", address: address)
        let long = await keys.has(id: longID, address: address)
        #expect(short)
        #expect(long)
    }

    @Test func refusesAStoredValueThatIsNotAPrintableKey() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        store.seed(account: "brain@api.openai.com", service: service, value: "not a key with spaces")
        do {
            _ = try await keys.key(id: "brain", address: "https://api.openai.com/v1")
            Issue.record("read a value that is not a key")
        } catch let failure as VegaFailure {
            #expect(failure.message == VegaKeys.keyProblem)
        }
        let present = await keys.has(id: "brain", address: "https://api.openai.com/v1")
        #expect(!present)
    }

    @Test func refusesAWrongAddress() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        for address in ["", "http://example.com/v1", "ftp://api.openai.com/v1", "https://user:pw@api.openai.com/v1", "https://api.openai.com/v1?x=1"] {
            do {
                try await keys.save("sk-test-12345678", id: "brain", address: address)
                Issue.record("saved a key for \(address)")
            } catch let failure as VegaFailure {
                #expect(failure.message == VegaKeys.addressProblem)
            }
        }
        #expect(store.recorded().isEmpty)
        let none = try await keys.key(id: "brain", address: "not an address")
        #expect(none == nil)
    }

    @Test func missingKeysAreNilAndRemovingIsQuiet() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        let address = "https://api.openai.com/v1"
        let none = try await keys.key(id: "brain", address: address)
        #expect(none == nil)
        try await keys.remove(id: "brain", address: address)

        let secret = "sk-remove-12345678"
        try await keys.save(secret, id: "search", address: searchAddress)
        try await keys.remove(id: "search", address: searchAddress)
        let removeCall = try #require(store.recorded().last)
        #expect(removeCall.arguments == ["delete-generic-password", "-a", "search@api.search.tinyfish.ai", "-s", service])
        let gone = try await keys.key(id: "search", address: searchAddress)
        #expect(gone == nil)
        let present = await keys.has(id: "search", address: searchAddress)
        #expect(!present)
        try await keys.remove(id: "search", address: searchAddress)
    }

    @Test func toolFailuresBecomeClearSentences() async throws {
        let store = VegaKeychainDouble(), service = testService()
        let keys = store.keys(service: service)
        store.failureStatus = 1
        do {
            try await keys.save("sk-test-12345678", id: "brain", address: "https://api.openai.com/v1")
            Issue.record("saved although the tool failed")
        } catch let failure as VegaFailure {
            #expect(failure.message == "The key could not be saved in the Keychain.")
        }
        do {
            _ = try await keys.key(id: "brain", address: "https://api.openai.com/v1")
            Issue.record("read although the tool failed")
        } catch let failure as VegaFailure {
            #expect(failure.message == "The key could not be read from the Keychain.")
        }
        do {
            try await keys.remove(id: "brain", address: "https://api.openai.com/v1")
            Issue.record("removed although the tool failed")
        } catch let failure as VegaFailure {
            #expect(failure.message == "The key could not be removed from the Keychain.")
        }
    }

    @Test func realKeychainRoundTripOrSkipsWhenBlocked() async throws {
        let service = testService()
        let keys = VegaKeys(service: service)
        let address = "https://example.com/v1"
        let secret = "sk-real-\(UUID().uuidString)"
        do {
            try await keys.save(secret, id: "brain", address: address)
        } catch {
            // The sandbox has no Keychain. The tests above cover the same steps without it.
            return
        }
        let present = await keys.has(id: "brain", address: address)
        #expect(present)
        let read = try? await keys.key(id: "brain", address: address)
        #expect(read == secret)
        let elsewhere = try? await keys.key(id: "brain", address: "https://example.org/v1")
        #expect(elsewhere == nil)
        try? await keys.remove(id: "brain", address: address)
        let gone = await keys.has(id: "brain", address: address)
        #expect(!gone)
    }

    @Test func securityProcessIsStoppedAtItsTimeLimit() async throws {
        let limits = VegaKeys.Limits(plain: .seconds(20), prompt: .seconds(90))
        #expect(VegaKeys.timeLimit(for: ["find-generic-password", "-a", "brain@host", "-s", "svc", "-w"], limits) == .seconds(90))
        #expect(VegaKeys.timeLimit(for: ["delete-generic-password", "-a", "brain@host", "-s", "svc"], limits) == .seconds(20))
        #expect(VegaKeys.timeLimit(for: ["-i"], limits) == .seconds(20))

        let tool = URL(fileURLWithPath: "/bin/sh")
        let quick = try await VegaKeys.runSecurity(["-c", "printf hello"], nil, tool: tool,
                                                   limits: VegaKeys.Limits(plain: .seconds(2), prompt: .seconds(2)))
        #expect(quick.status == 0 && String(decoding: quick.output, as: UTF8.self) == "hello")

        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("vega-keys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pidFile = folder.appendingPathComponent("pid")
        let command = "echo $$ > '\(pidFile.path)'; exec sleep 30"
        let start = ContinuousClock.now
        do {
            _ = try await VegaKeys.runSecurity(["-c", command], nil, tool: tool,
                                               limits: VegaKeys.Limits(plain: .milliseconds(150), prompt: .milliseconds(150)))
            Issue.record("the security process was not stopped")
        } catch let failure as VegaFailure {
            #expect(failure.message == "The Mac's keychain did not answer. Try again.")
        }
        #expect(start.duration(to: .now) < .seconds(3))
        var pid: Int32 = 0
        for _ in 0..<40 {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let value = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                pid = value
                if kill(pid, 0) != 0 { break }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(pid > 0)
        #expect(pid > 0 && kill(pid, 0) != 0)
    }
}
