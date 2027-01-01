import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The box of the live voice (Gemini Live): it sees the PC's screen as a picture with numbers on everything that can
// be used, keeps a to-do list, does one step at a time and gets a fresh picture after every step.
// The assistant (DeepSeek) has a box of its own (Pilot) and shares nothing with this but the PC, the eyes and the Guard.

/// One thing on the screen that can be used, with the number drawn on it.
public struct AgentMark: Sendable, Equatable {
    public let number: Int
    /// "button", "link", "field", "text", "tab", "switch", "menu", "list" and so on, in plain words.
    public let kind: String
    public let name: String
    /// 0 to 1 across the picture.
    public let box: CGRect
    /// For a switch, a check box or a tab: whether it is on. nil when it has no such state.
    public let on: Bool?
    /// True when the name is the words typed inside the field, not its label or its name from Windows.
    public let byValue: Bool
    public init(number: Int, kind: String, name: String, box: CGRect, on: Bool? = nil, byValue: Bool = false) {
        self.number = number; self.kind = kind; self.name = name; self.box = box; self.on = on; self.byValue = byValue
    }
    public var middle: CGPoint { CGPoint(x: box.midX, y: box.midY) }
    // Whether the name came from typed words is no part of a mark's identity.
    public static func == (a: AgentMark, b: AgentMark) -> Bool {
        a.number == b.number && a.kind == b.kind && a.name == b.name && a.box == b.box && a.on == b.on
    }
}

/// The screen as the voice sees it.
public struct AgentView: Sendable {
    /// The picture with the numbers drawn on it, for the voice.
    public let jpeg: Data
    public let marks: [AgentMark]
    /// The title of the front window, or nil when the PC does not say.
    public let window: String?
    /// What the picture was made of, for the Guard and for comparing.
    public let sight: Sight
    /// The open windows and how each stands, when the helper says so.
    public let windows: [WindowState]
    /// A close-up of the place in use, without numbers, as the second picture for the voice.
    public let closeUp: Data?
    /// The picture the view was made from, before it was shrunken, when known.
    let source: CGImage?
    public init(jpeg: Data, marks: [AgentMark], window: String?, sight: Sight, windows: [WindowState] = [], closeUp: Data? = nil) {
        self.jpeg = jpeg; self.marks = marks; self.window = window; self.sight = sight; self.windows = windows
        self.closeUp = closeUp; self.source = nil
    }
    init(jpeg: Data, marks: [AgentMark], window: String?, sight: Sight, windows: [WindowState] = [], closeUp: Data?, source: CGImage?) {
        self.jpeg = jpeg; self.marks = marks; self.window = window; self.sight = sight; self.windows = windows
        self.closeUp = closeUp; self.source = source
    }
    func withCloseUp(_ data: Data?) -> AgentView {
        AgentView(jpeg: jpeg, marks: marks, window: window, sight: sight, windows: windows, closeUp: data, source: source)
    }
}

public extension AgentView {
    /// True when a password, code or card field is on the screen: pictures are kept back then.
    var hasSecretField: Bool { AgentOwner.secretField(in: self) != nil }
    /// The screen of this view as AgentClean compares screens.
    var fingerprint: [UInt8]? { source.map(AgentClean.fingerprint) }
}

/// Why the voice is asked for a clean picture of the screen.
public enum AgentCleanReason: Sendable, Equatable {
    case speech
    case lost
    case reconnect
}

/// The whole screen without numbers or boxes, for the live voice while the owner speaks.
public enum AgentClean {
    public static let maxWidth = 1280
    public static let maxBytes = 200_000
    public static let leastQuality = 0.7

    /// A small grey copy, fine enough that another file name or an opened list shows in it.
    public static func fingerprint(_ image: CGImage) -> [UInt8] {
        let w = 320, h = 180
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// Whether two of them show the same screen. A blinking cursor or a moved mouse pointer is no other screen.
    public static func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        return zip(a, b).count { abs(Int($0) - Int($1)) > 12 } < 16
    }

    /// The whole picture, at most 1280 wide and without numbers, as JPEG at quality 0.7 or better and about 200 KB at most.
    public static func picture(_ image: CGImage) -> Data? {
        guard image.width > 0, image.height > 0 else { return nil }
        let width = min(maxWidth, image.width)
        let height = max(1, Int((CGFloat(width) * CGFloat(image.height) / CGFloat(image.width)).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let out = context.makeImage() else { return nil }
        var last: Data?
        for quality in [0.8, 0.75, 0.7] {
            guard let data = encode(out, quality: quality) else { return last }
            if data.count <= maxBytes { return data }
            last = data
        }
        return last
    }

    private static func encode(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// A place given by x and y from 0 to 1000 across the picture, with what to do there and what is meant.
public struct AgentPoint: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable { case click, double, right, hover }
    public let x: Int
    public let y: Int
    /// 1 the whole screen, 2 the close-up that came with the newest answer.
    public let picture: Int
    public let action: Action
    public let target: String
    public init(x: Int, y: Int, picture: Int = 1, action: Action = .click, target: String) {
        self.x = x; self.y = y; self.picture = picture; self.action = action; self.target = target
    }
}

/// One step on the PC. A mark is a number in the newest list.
public enum AgentDo: Sendable, Equatable {
    /// Goes to the window that is already open; `fresh` starts another one.
    case open(String, fresh: Bool = false)
    case site(String, search: String?)
    case folder(String)
    case show(String)
    case close(String)
    case click(mark: Int, double: Bool, right: Bool)
    /// With a mark, that field is clicked first. Line breaks in the words are typed as line breaks.
    case type(String, mark: Int?, enter: Bool)
    /// Replaces the whole content of the box with exactly these words. Empty words clear the box.
    case fill(String, mark: Int)
    /// Chooses the entry called these words in a drop-down or list.
    case pick(String, mark: Int)
    /// Turns a check box, switch or radio button on or off.
    case tick(mark: Int, on: Bool)
    case press(KeyPress, times: Int = 1)
    /// Rests the mouse on it, so that what only shows under the mouse appears.
    case hover(mark: Int)
    /// Clicks, double-clicks, right-clicks or hovers at an x and y place on picture 1 or the newest close-up (picture 2).
    case point(AgentPoint)
    /// Shows a place larger as a close-up of a third of the screen. No click.
    case lookClose(x: Int?, y: Int?, mark: Int?)
    /// Clicks a slider or a timeline at a share of its length, 0 to 100 from its left end.
    case slide(mark: Int, percent: Double)
    /// Puts a window left, right, full, normal or minimize (Command.places). Without a name, the one in front.
    case place(String?, String)
    case scroll(down: Bool, pages: Int, mark: Int?)
    case drag(from: Int, to: Int)
    case volume(Int)
    case mute(Bool)
    case wait(Double)
    /// Moves the file to the Recycle Bin. `folder` is optional: the hand looks it up.
    case deleteFile(name: String, folder: String?)
    /// Renames a file inside its folder.
    case renameFile(name: String, folder: String?, to: String)
    /// Moves a file to another folder.
    case moveFile(name: String, folder: String?, to: String)
    /// Copies a file to the Mac by way of the folder for the Mac on the PC. The file on the PC stays.
    case sendToMac(name: String, folder: String?)
    case emptyBin
    case openBin
    /// Waits for the owner to do what only they can do, like type a password, solve a captcha or enter a code.
    case owner(String)
    /// Points at things with numbered notes while the owner does it by hand.
    case teach([AgentNote])
    /// Draws a picture on the canvas in front. The parts are JSON; places in it run from 0 to 1000 across the canvas.
    case draw(String, mark: Int?)
}

/// One numbered note beside a thing on the screen.
public struct AgentNote: Sendable, Equatable {
    public let mark: Int
    public let words: String
    public init(mark: Int, words: String) { self.mark = mark; self.words = words }
}

/// A note with its place on the PC's picture, 0 to 1.
public struct PlacedNote: Sendable, Equatable {
    public let number: Int
    public let words: String
    public let box: CGRect
    public init(number: Int, words: String, box: CGRect) { self.number = number; self.words = words; self.box = box }
}

/// What the owner did while the notes were up.
public enum OwnerDid: Sendable, Equatable {
    /// All of them, in order, by their number.
    case all
    /// Clicked these notes and then nothing more for the whole wait.
    case some([Int])
    case nothing
    /// The stream window is not where the owner could see notes.
    case hidden
}

/// Shows notes over the stream. The app does it; tests put their own in.
public protocol AgentTeacher: Sendable {
    /// Shows them and waits until the owner has clicked each place, or the time is up. The notes go away at its end.
    func teach(_ notes: [PlacedNote], seconds: Double) async throws -> OwnerDid
}

/// What the voice says the last step did, judged by the newest picture.
public enum AgentWorked: String, Sendable, Equatable {
    case yes, no, unknown
}

public struct AgentStep: Sendable, Equatable {
    /// What the voice says the newest picture shows.
    public let see: String
    /// The point of the list this step belongs to, from 1.
    public let point: Int
    public let act: AgentDo
    /// Steps done right after it without a new picture. They never use a number.
    public let then: [AgentDo]
    /// Whether the last step did what the voice wanted, judged by the newest picture.
    public let worked: AgentWorked
    /// The name of the thing she means, to compare with what really has that number.
    public let target: String?
    /// The owner's own words for this job said not to save: one plain "Don't Save" click needs no question.
    public let ownerSaidNotToSave: Bool
    /// Where she sees the thing in the picture, given beside its number: both must mean the same thing.
    public let place: AgentPoint?
    public init(see: String, point: Int, act: AgentDo, then: [AgentDo] = [], worked: AgentWorked = .unknown, target: String? = nil,
                ownerSaidNotToSave: Bool = false, place: AgentPoint? = nil) {
        self.see = see; self.point = point; self.act = act; self.then = then; self.worked = worked; self.target = target
        self.ownerSaidNotToSave = ownerSaidNotToSave; self.place = place
    }
}

/// The owner's wish and its to-do list.
public struct AgentJob: Sendable, Equatable {
    public enum State: String, Sendable { case open, working, done, left }
    public struct Point: Sendable, Equatable {
        public let text: String
        public var state: State
        public init(_ text: String, state: State = .open) { self.text = text; self.state = state }
    }
    public var wish: String
    public var todo: [Point]
    /// The owner's own words for this job, as the app heard them.
    public var ownerWords: String
    /// The owner's words when the job began, to tell whether anything new was said.
    public var startWords: String
    /// Serious intents the owner agreed to aloud after the app asked her.
    public var granted: Set<AgentOwnWish.Intent>
    public init(wish: String, todo: [Point], ownerWords: String = "", granted: Set<AgentOwnWish.Intent> = []) {
        self.wish = wish
        self.todo = todo
        self.ownerWords = ownerWords
        self.startWords = ownerWords
        self.granted = granted
    }
}

/// What a step came to.
public struct AgentResult: Sendable {
    public enum End: Sendable, Equatable {
        /// The step was carried out. Whether it did what was meant, the picture shows.
        case did
        /// It could not be carried out; another way may work.
        case cant
        /// The Guard or the owner said no. Not to be tried another way.
        case refused
    }
    public let end: End
    /// One or two plain sentences for the voice.
    public let say: String
    /// The screen after it. nil only when there is no picture to be had.
    public let view: AgentView?
    /// Whether the screen looks different from before the step.
    public let changed: Bool
    /// For each action, whether it changed the screen. For type with Enter, count only the Enter.
    public let changes: [Bool]
    /// A close-up of exactly this area of the screen, in 0...1, instead of the usual one.
    let closeUpArea: CGRect?
    public init(end: End, say: String, view: AgentView?, changed: Bool, changes: [Bool] = [], closeUpArea: CGRect? = nil) {
        self.end = end; self.say = say; self.view = view; self.changed = changed; self.changes = changes; self.closeUpArea = closeUpArea
    }
}

/// The hands of one job, from its first look to its end. Remembers the newest view, so numbers always mean that picture.
public protocol AgentHands: Sendable {
    func look() async throws -> AgentView
    func perform(_ step: AgentStep) async throws -> AgentResult
}

/// What goes back to the voice for one call.
public struct AgentReply: Sendable {
    public let text: String
    public let jpeg: Data?
    /// A close-up of the place in use, without numbers, sent after the numbered picture.
    public let closeUp: Data?
    /// True when the step came to nothing or the screen stayed the same.
    public let stuck: Bool
    /// True when the job is over because of this (the owner stopped it, the stream is gone).
    public let over: Bool
    /// For each action, whether it changed the screen. For type with Enter, count only the Enter.
    public let actionChanges: [Bool]
    public init(text: String, jpeg: Data? = nil, closeUp: Data? = nil, stuck: Bool = false, over: Bool = false, actionChanges: [Bool] = []) {
        self.text = text; self.jpeg = jpeg; self.closeUp = closeUp; self.stuck = stuck; self.over = over; self.actionChanges = actionChanges
    }
}

/// What the app does for the desk. All on the main actor.
public struct AgentApp {
    /// Takes the PC for a new job and looks at it.
    public var begin: @MainActor (AgentJob) async -> AgentReply
    /// Shows a changed list and looks again.
    public var change: @MainActor (AgentJob) async -> AgentReply
    public var act: @MainActor (AgentStep, AgentJob) async -> AgentReply
    /// Lets go of the PC. The text is what the owner reads in the bar.
    public var finish: @MainActor (_ say: String, _ done: Bool, AgentJob) async -> Void
    public var ownerInput: @MainActor () -> Void
    /// One quiet look at the PC while it is the owner's turn, with no input. nil when it could not look.
    public var look: @MainActor () async -> AgentView?
    /// A clean picture of the whole screen now, without numbers, or nil when none may be taken.
    public var clean: @MainActor (AgentCleanReason) async -> Data?
    /// The web look-up for help when a point keeps failing: nil without search or its key.
    public var web: @MainActor () async -> (any WebLook)?
    /// Short notes of jobs that worked, for a hint at a new plan and to keep one that worked.
    public var notes: Notes?
    /// Whether notes are kept now.
    public var remembers: @MainActor () -> Bool
    /// Shows her the PC once more before "done" counts.
    public var checksDone: Bool
    public init(
        begin: @escaping @MainActor (AgentJob) async -> AgentReply = { _ in AgentReply(text: "") },
        change: @escaping @MainActor (AgentJob) async -> AgentReply = { _ in AgentReply(text: "") },
        act: @escaping @MainActor (AgentStep, AgentJob) async -> AgentReply = { _, _ in AgentReply(text: "") },
        finish: @escaping @MainActor (String, Bool, AgentJob) async -> Void = { _, _, _ in },
        ownerInput: @escaping @MainActor () -> Void = {},
        look: @escaping @MainActor () async -> AgentView? = { nil },
        clean: @escaping @MainActor (AgentCleanReason) async -> Data? = { _ in nil },
        web: @escaping @MainActor () async -> (any WebLook)? = { nil },
        notes: Notes? = nil,
        remembers: @escaping @MainActor () -> Bool = { true },
        checksDone: Bool = false
    ) {
        self.begin = begin; self.change = change; self.act = act; self.finish = finish; self.look = look
        self.clean = clean
        self.ownerInput = ownerInput
        self.web = web; self.notes = notes; self.remembers = remembers; self.checksDone = checksDone
    }
}

public enum Agent {
    /// The live voice of Google uses its own box.
    public static let on = true
    /// A job never takes more steps than this without new words from the owner.
    public static let steps = 40
}

/// One call of the voice, read.
public enum AgentCall: Sendable, Equatable {
    case plan(wish: String, todo: [String])
    case act(AgentStep)
    /// `proof`: what in the newest picture shows it. `say`: one short sentence for the owner's bar.
    /// `checks`: for each point of the list, what in the newest picture shows that it is done.
    case finish(done: Bool, proof: String, say: String, checks: [String] = [])
}
