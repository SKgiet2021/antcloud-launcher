import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A log of one test: what the owner and the voice said, every call with its steps, every result, and the
/// screen where a job failed. Off unless the owner asks for it, since it holds their words. Stays on this Mac.
public enum TalkLog {
    public static let on = UserDefaults.standard.bool(forKey: "VegaTalkLog")
    public static let folder = URL.libraryDirectory.appending(path: "Logs/Antcloud/vega-talk")
    private static let queue = DispatchQueue(label: "vega-talk-log")
    private static let start = Date.now

    public static func note(_ kind: String, _ text: String) {
        guard on else { return }
        let now = Date.now
        queue.async {
            let clock = now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
            let line = "\(clock) \(String(format: "%8.2f", now.timeIntervalSince(start)))  \(kind)  \(text.replacingOccurrences(of: "\n", with: " / "))\n"
            guard let file = ready("talk.log") else { return }
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            }
        }
    }

    /// Keeps the picture and names it in the log. The close-up is kept next to it with "-close" added.
    public static func picture(_ image: CGImage, _ why: String, closeUp: Data? = nil) {
        guard on else { return }
        let number = Int(Date.now.timeIntervalSince1970 * 10)
        let name = "\(number).jpg"
        note("PICTURE", "\(name)  \(why)")
        queue.async {
            guard let file = ready(name), let to = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.6, kCGImageDestinationImageMaxPixelSize: 1280] as CFDictionary)
            CGImageDestinationFinalize(to)
            if let closeUp, let closeFile = ready("\(number)-close.jpg"), let handle = try? FileHandle(forWritingTo: closeFile) {
                defer { try? handle.close() }
                try? handle.write(contentsOf: closeUp)
            }
        }
    }

    /// Keeps a clean picture that went out without numbers, and names it in the log.
    public static func shown(_ jpeg: Data) {
        guard on, !jpeg.isEmpty else { return }
        let number = Int(Date.now.timeIntervalSince1970 * 10)
        let name = "\(number)-clean.jpg"
        note("SHOWN  ", name)
        queue.async {
            guard let file = ready(name), let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: jpeg)
        }
    }

    /// Only the owner's account may read it.
    private static func ready(_ name: String) -> URL? {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: name)
        if !files.fileExists(atPath: file.path) {
            files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        return file
    }
}
