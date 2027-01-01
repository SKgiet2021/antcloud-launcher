import AppKit
import Darwin
import Foundation
import os

/// Which of the stream's processes is the main stream. The second display runs the
/// same app with the argument `--second-display`, so both have the same bundle id.
public enum StreamProcess {
    public static let bundleIdentifier = "com.antcloud-clone.stream"
    public static let secondDisplayArgument = "--second-display"

    /// The running main stream, never the second display. Nil when only the second display runs.
    @MainActor
    public static func mainStream() -> NSRunningApplication? {
        mainStream(among: NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier))
    }

    /// Skip a process that went away between the workspace snapshot and the lookup.
    @MainActor
    public static func mainStream(among apps: [NSRunningApplication]) -> NSRunningApplication? {
        apps.first { !$0.isTerminated && secondDisplay(pid: $0.processIdentifier) == false }
    }

    /// The first pid that is not a second display, the way `mainStream(among:)` picks its app.
    public static func mainStreamPid(among pids: [pid_t]) -> pid_t? {
        pids.first { secondDisplay(pid: $0) == false }
    }

    /// A bundle URL cannot pick between two copies. Before launch we can
    /// yield to the bundle only when no copy is running yet.
    @MainActor
    public static func canTargetBundle(for main: NSRunningApplication?) -> Bool {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        return canTargetBundle(for: main?.processIdentifier, among: apps.filter { !$0.isTerminated }.map(\.processIdentifier))
    }

    static func canTargetBundle(for main: pid_t?, among pids: [pid_t]) -> Bool {
        if let main { return pids == [main] }
        return pids.isEmpty
    }

    /// Whether this process runs with `--second-display` among its arguments.
    /// A process that is gone or cannot be read is not a second display.
    public static func isSecondDisplay(pid: pid_t) -> Bool {
        secondDisplay(pid: pid) == true
    }

    private static func secondDisplay(pid: pid_t) -> Bool? {
        guard pid > 0, let start = startTime(of: pid) else { return nil }
        if let known = remembered.withLock({ $0[pid] }), known.start == start { return known.second }
        // An answer that could not be read is not remembered: the next question asks again.
        guard let block = procArgs2(of: pid), let args = arguments(inProcArgs2: block), !args.isEmpty else { return nil }
        let second = args.contains(Array(secondDisplayArgument.utf8))
        // A process that is only just starting may still show what it was started from: a "no" counts later.
        if !second, Date.now.timeIntervalSince1970 - Double(start.seconds) < 3 { return false }
        remembered.withLock { entries in
            // Place for a few dozen processes; a long-running Mac never keeps an unbounded table.
            if entries.count >= 256 { entries.removeAll() }
            entries[pid] = Remembered(start: start, second: second)
        }
        return second
    }

    /// Whether a process that has just ended was the second display. Its arguments can no
    /// longer be read then, so the answer remembered while it ran is used.
    public static func wasSecondDisplay(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if startTime(of: pid) != nil { return isSecondDisplay(pid: pid) }
        return remembered.withLock { $0[pid]?.second ?? false }
    }

    // MARK: Reading the arguments of a process

    /// The arguments in a KERN_PROCARGS2 block, or nil when the block is empty, malformed
    /// or cut off inside the arguments. The block holds argc, the executable's path, NULs,
    /// argc NUL-ended arguments, and then the environment, which is not part of argv.
    /// Arguments are bytes, since an argument need not be valid UTF-8.
    public static func arguments(inProcArgs2 buffer: [UInt8]) -> [[UInt8]]? {
        let header = MemoryLayout<Int32>.size
        guard buffer.count >= header else { return nil }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        // Each argument needs at least its ending NUL, so a larger count cannot be real.
        guard argc >= 0, Int(argc) <= buffer.count else { return nil }
        var index = header
        // The executable's path, then one or more NULs before the first argument.
        while index < buffer.count, buffer[index] != 0 { index += 1 }
        guard index < buffer.count else { return nil }
        while index < buffer.count, buffer[index] == 0 { index += 1 }
        var args: [[UInt8]] = []
        args.reserveCapacity(Int(argc))
        for _ in 0..<Int(argc) {
            let start = index
            while index < buffer.count, buffer[index] != 0 { index += 1 }
            guard index < buffer.count else { return nil }
            args.append(Array(buffer[start..<index]))
            index += 1
        }
        return args
    }

    /// Whether a KERN_PROCARGS2 block carries the exact argument `--second-display` in argv.
    public static func isSecondDisplay(inProcArgs2 buffer: [UInt8]) -> Bool {
        guard let args = arguments(inProcArgs2: buffer) else { return false }
        let wanted = Array(secondDisplayArgument.utf8)
        return args.contains(wanted)
    }

    /// The block the kernel keeps for this process, or nil when it is gone or cannot be read.
    static func procArgs2(of pid: pid_t) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        // The kernel reports how much room the whole block needs. A smaller buffer is
        // filled with zeros and still reports success, so the block must fit wholly.
        var needed = 0
        guard sysctl(&mib, 3, nil, &needed, nil, 0) == 0, needed > MemoryLayout<Int32>.size else { return nil }
        let limit = 8 * 1024 * 1024
        var capacity = min(max(needed + 1024, 4096), limit)
        while true {
            var buffer = [UInt8](repeating: 0, count: capacity)
            var size = capacity
            guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 0 else { return nil }
            // A block that filled the buffer exactly may have been cut off: ask again with more room.
            if size < capacity || capacity == limit {
                return size < buffer.count ? Array(buffer[0..<size]) : buffer
            }
            capacity = min(capacity * 2, limit)
        }
    }

    // MARK: Remembering an answer per pid and start time

    private struct StartTime: Equatable, Sendable {
        let seconds: UInt64
        let microseconds: UInt64
    }

    private struct Remembered: Sendable {
        let start: StartTime
        let second: Bool
    }

    private static let remembered = OSAllocatedUnfairLock<[pid_t: Remembered]>(initialState: [:])

    /// A pid can be used again by another process, so the start time tells two uses apart.
    private static func startTime(of pid: pid_t) -> StartTime? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return StartTime(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
    }
}
