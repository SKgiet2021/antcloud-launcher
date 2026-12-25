import Foundation

/// Incrementally splits a byte stream into newline-delimited protocol lines.
///
/// Handles partial lines (data arriving in arbitrary chunks), strips a
/// trailing carriage return, ignores empty lines, and retains lines up to
/// `maxLineBytes` (10 MB by default). A longer line is left out up to its end
/// and counted, so memory stays bounded and the lines around it still arrive.
public struct LineFramer: Sendable {
    public static let defaultMaxLineBytes = 10 * 1024 * 1024

    public let maxLineBytes: Int
    /// How many lines were left out for their length.
    public private(set) var skippedLines = 0
    private var buffer = Data()
    private var isSkipping = false

    public init(maxLineBytes: Int = LineFramer.defaultMaxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }

    /// Appends a chunk and returns every complete line in order.
    public mutating func append(_ chunk: Data) -> [Data] {
        var lines: [Data] = []
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            keep(chunk[start..<newline])
            if let line = finish() {
                lines.append(line)
            }
            start = chunk.index(after: newline)
        }
        keep(chunk[start...])
        return lines
    }

    /// Ends the current line and returns it. At EOF these are the last bytes.
    public mutating func finish() -> Data? {
        defer {
            buffer.removeAll(keepingCapacity: true)
            isSkipping = false
        }
        if buffer.last == 0x0D {
            buffer.removeLast()
        }
        return buffer.isEmpty ? nil : buffer
    }

    private mutating func keep(_ piece: Data) {
        guard !isSkipping else { return }
        if buffer.count + piece.count > maxLineBytes {
            isSkipping = true
            skippedLines += 1
            buffer.removeAll()
        } else {
            buffer.append(piece)
        }
    }
}
