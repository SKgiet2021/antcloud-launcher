import Foundation
import Testing
@testable import VegaKit

/// Builds a KERN_PROCARGS2 block the way the kernel lays it out: argc, executable path, NULs, arguments, environment.
private func procArgsBlock(
    executable: [UInt8] = Array("/Applications/Antcloud Stream.app/Contents/MacOS/stream".utf8),
    arguments: [[UInt8]],
    environment: [[UInt8]] = [Array("HOME=/Users/someone".utf8)],
    padding: Int = 3,
    argc: Int32? = nil
) -> [UInt8] {
    var bytes: [UInt8] = []
    withUnsafeBytes(of: (argc ?? Int32(arguments.count))) { bytes.append(contentsOf: $0) }
    bytes.append(contentsOf: executable)
    bytes.append(0)
    bytes.append(contentsOf: [UInt8](repeating: 0, count: padding))
    for argument in arguments {
        bytes.append(contentsOf: argument)
        bytes.append(0)
    }
    for entry in environment {
        bytes.append(contentsOf: entry)
        bytes.append(0)
    }
    return bytes
}

private func utf8(_ strings: String...) -> [[UInt8]] { strings.map { Array($0.utf8) } }

@Suite struct StreamProcessParsingTests {
    @Test func emptyAndTinyBlocksAreNotASecondDisplay() {
        for block: [UInt8] in [[], [0], [1, 0], [0, 0, 0]] {
            #expect(StreamProcess.arguments(inProcArgs2: block) == nil)
            #expect(!StreamProcess.isSecondDisplay(inProcArgs2: block))
        }
    }

    @Test func theMainStreamWithoutTheArgumentIsNotASecondDisplay() {
        let args = utf8("/Applications/Antcloud Stream.app/Contents/MacOS/stream", "--connect", "host=10.0.0.2")
        let block = procArgsBlock(arguments: args)
        #expect(StreamProcess.arguments(inProcArgs2: block) == args)
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: block))
    }

    @Test func theExactArgumentAnywhereMarksTheSecondDisplay() {
        let second = utf8("/Applications/Antcloud Stream.app/Contents/MacOS/stream", "--second-display")
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: procArgsBlock(arguments: second)))
        #expect(StreamProcess.arguments(inProcArgs2: procArgsBlock(arguments: second)) == second)

        let first = utf8("--second-display", "--connect")
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: procArgsBlock(arguments: first)))

        let last = utf8("stream", "--connect", "host=x", "--fullscreen", "--second-display")
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: procArgsBlock(arguments: last)))
    }

    @Test func theArgumentOnlyInTheEnvironmentDoesNotCount() {
        let block = procArgsBlock(
            arguments: utf8("/Applications/Antcloud Stream.app/Contents/MacOS/stream", "--connect"),
            environment: utf8("HOME=/Users/someone", "--second-display", "ANTCLOUD_ARGS=--second-display")
        )
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: block))
        // The environment is not part of the arguments either.
        #expect(StreamProcess.arguments(inProcArgs2: block) == utf8("/Applications/Antcloud Stream.app/Contents/MacOS/stream", "--connect"))
    }

    @Test func longerAndDifferentArgumentsDoNotCount() {
        for wrong in ["--second-display-x", "--second-display=1", "x--second-display", "--second", "--Second-Display", "--second-displays", " --second-display", "--second-display "] {
            let block = procArgsBlock(arguments: [Array("/usr/bin/stream".utf8), Array(wrong.utf8)])
            #expect(!StreamProcess.isSecondDisplay(inProcArgs2: block), "\(wrong) must not count")
        }
    }

    @Test func manyArgumentsAreAllReadAndTheLastCounts() {
        var args = utf8("/Applications/Antcloud Stream.app/Contents/MacOS/stream")
        args += (0..<120).map { Array("--setting-\($0)=value".utf8) }
        let without = procArgsBlock(arguments: args, environment: utf8("PATH=/usr/bin:/bin", "LANG=en_US.UTF-8"), padding: 12)
        #expect(StreamProcess.arguments(inProcArgs2: without) == args)
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: without))

        let with = args + utf8("--second-display")
        let block = procArgsBlock(arguments: with)
        #expect(StreamProcess.arguments(inProcArgs2: block) == with)
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: block))
    }

    @Test func argumentsThatAreNotUTF8AreKeptAsBytes() {
        let odd: [UInt8] = [0x2D, 0x66, 0xFF, 0xFE, 0x80, 0xC0, 0x2D]
        let args = [Array("/usr/bin/stream".utf8), odd]
        let block = procArgsBlock(arguments: args)
        #expect(StreamProcess.arguments(inProcArgs2: block) == args)
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: block))

        let withFlag = procArgsBlock(arguments: args + [Array("--second-display".utf8)])
        #expect(StreamProcess.arguments(inProcArgs2: withFlag) == args + [Array("--second-display".utf8)])
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: withFlag))

        // A non-UTF8 executable path is fine too.
        let oddPath = procArgsBlock(executable: [0xFF, 0x80, 0x2F, 0xFE], arguments: utf8("--second-display"))
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: oddPath))
    }

    @Test func aBlockCutOffInsideTheArgumentsIsUnreadable() {
        let args = utf8("/usr/bin/stream", "--connect", "--second-display")
        // Without an environment the block ends at the last argument's ending NUL.
        let block = procArgsBlock(arguments: args, environment: [])
        for cut in 0..<block.count {
            let piece = Array(block[0..<cut])
            #expect(StreamProcess.arguments(inProcArgs2: piece) == nil, "cut at \(cut)")
            #expect(!StreamProcess.isSecondDisplay(inProcArgs2: piece), "cut at \(cut)")
        }
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: block))
    }

    @Test func aBlockCutOffInsideTheEnvironmentStillHasItsArguments() {
        let complete = procArgsBlock(
            arguments: utf8("/usr/bin/stream", "--connect", "--second-display"),
            environment: utf8("HOME=/Users/someone", "PATH=/usr/bin:/bin")
        )
        let envStart = complete.count - 10
        let piece = Array(complete[0..<envStart])
        #expect(StreamProcess.isSecondDisplay(inProcArgs2: piece))
        #expect(StreamProcess.arguments(inProcArgs2: piece) == utf8("/usr/bin/stream", "--connect", "--second-display"))
    }

    @Test func noArgumentsIsNoSecondDisplay() {
        let block = procArgsBlock(arguments: [], environment: utf8("--second-display"))
        #expect(StreamProcess.arguments(inProcArgs2: block) == [])
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: block))
    }

    @Test func aWrongArgcIsRejected() {
        // More arguments claimed than the block can hold.
        let tooMany = procArgsBlock(arguments: utf8("/usr/bin/stream"), argc: 50)
        #expect(StreamProcess.arguments(inProcArgs2: tooMany) == nil)
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: tooMany))
        // Fewer arguments claimed than present: the rest is read as environment, never as an argument.
        let tooFew = procArgsBlock(arguments: utf8("/usr/bin/stream", "--second-display", "x"), argc: 1)
        #expect(StreamProcess.arguments(inProcArgs2: tooFew) == utf8("/usr/bin/stream"))
        #expect(!StreamProcess.isSecondDisplay(inProcArgs2: tooFew))
        // A negative count is garbage.
        let negative = procArgsBlock(arguments: utf8("/usr/bin/stream"), argc: -1)
        #expect(StreamProcess.arguments(inProcArgs2: negative) == nil)
    }
}

@Suite(.serialized) struct StreamProcessLiveTests {
    private func spawn(_ arguments: [String], environment: [String: String]? = nil) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        if let environment { process.environment = environment }
        try process.run()
        // The system needs a moment until the new process shows its own arguments.
        let wanted = arguments.contains(StreamProcess.secondDisplayArgument)
        for _ in 0..<100 where wanted && process.isRunning && !StreamProcess.isSecondDisplay(pid: process.processIdentifier) {
            usleep(10_000)
        }
        return process
    }

    private func stop(_ process: Process) {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    @Test func aRealProcessWithTheArgumentIsASecondDisplay() throws {
        let process = try spawn(["-c", "sleep 30", "--second-display"])
        defer { stop(process) }
        let pid = process.processIdentifier
        #expect(StreamProcess.isSecondDisplay(pid: pid))
        // Asked again from the remembered answer.
        #expect(StreamProcess.isSecondDisplay(pid: pid))
        #expect(StreamProcess.wasSecondDisplay(pid: pid))

        stop(process)
        // Gone: no longer a second display to a fresh question, but remembered as the one that just ended.
        #expect(!StreamProcess.isSecondDisplay(pid: pid))
        #expect(StreamProcess.wasSecondDisplay(pid: pid))
    }

    @Test func aRealProcessWithoutTheArgumentIsTheMainStream() throws {
        let process = try spawn(["-c", "sleep 30"])
        defer { stop(process) }
        let pid = process.processIdentifier
        #expect(!StreamProcess.isSecondDisplay(pid: pid))
        #expect(!StreamProcess.wasSecondDisplay(pid: pid))
    }

    @Test func aRealProcessWithTheArgumentOnlyInItsEnvironmentIsTheMainStream() throws {
        var environment = ProcessInfo.processInfo.environment
        environment["--second-display"] = "1"
        environment["ANTCLOUD_ARGS"] = "--second-display"
        let process = try spawn(["-c", "sleep 30"], environment: environment)
        defer { stop(process) }
        #expect(!StreamProcess.isSecondDisplay(pid: process.processIdentifier))
    }

    @Test func missingAndFinishedProcessesAreNotSecondDisplays() throws {
        #expect(!StreamProcess.isSecondDisplay(pid: 0))
        #expect(!StreamProcess.isSecondDisplay(pid: -1))
        #expect(!StreamProcess.isSecondDisplay(pid: 999_999))
        let finished = try spawn(["-c", "exit 0", "--second-display"])
        let pid = finished.processIdentifier
        finished.waitUntilExit()
        #expect(!StreamProcess.isSecondDisplay(pid: pid))
    }

    @Test func mainStreamSkipsTheSecondDisplayWhicheverComesFirst() throws {
        let second = try spawn(["-c", "sleep 30", "--second-display"])
        defer { stop(second) }
        let main = try spawn(["-c", "sleep 30"])
        defer { stop(main) }
        let secondPid = second.processIdentifier, mainPid = main.processIdentifier
        // Whichever order the system lists them in, only the process without the argument counts.
        #expect(StreamProcess.mainStreamPid(among: [secondPid, mainPid]) == mainPid)
        #expect(StreamProcess.mainStreamPid(among: [mainPid, secondPid]) == mainPid)
        #expect(StreamProcess.mainStreamPid(among: [secondPid]) == nil)
        #expect(StreamProcess.mainStreamPid(among: []) == nil)
    }

    @Test func aDepartedProcessCannotWinTheMainStreamLookup() throws {
        let gone = try spawn(["-c", "exit 0", "--second-display"])
        let pid = gone.processIdentifier
        gone.waitUntilExit()
        #expect(StreamProcess.mainStreamPid(among: [pid]) == nil)
        #expect(StreamProcess.mainStreamPid(among: [pid, getpid()]) == getpid())
    }

    @Test func openingByBundleCannotChooseTheOtherWindow() {
        #expect(StreamProcess.canTargetBundle(for: nil, among: []))
        #expect(!StreamProcess.canTargetBundle(for: nil, among: [20]))
        #expect(StreamProcess.canTargetBundle(for: 10, among: [10]))
        #expect(!StreamProcess.canTargetBundle(for: 10, among: [20, 10]))
        #expect(!StreamProcess.canTargetBundle(for: 10, among: [20]))
    }

    @Test @MainActor func mainStreamAmongAppsIsNilWhenThereIsNone() {
        #expect(StreamProcess.mainStream(among: []) == nil)
    }
}
