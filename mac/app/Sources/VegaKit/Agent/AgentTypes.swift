import CoreGraphics
import Foundation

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
    public init(number: Int, kind: String, name: String, box: CGRect, on: Bool? = nil) {
        self.number = number; self.kind = kind; self.name = name; self.box = box; self.on = on
    }
    public var middle: CGPoint { CGPoint(x: box.midX, y: box.midY) }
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

/// One step on the PC. A mark is a number in the newest picture.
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
    case emptyBin
    case openBin
    /// Waits for the owner to do what only they can do, like type a password, solve a captcha or enter a code.
    case owner(String)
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
    public init(see: String, point: Int, act: AgentDo, then: [AgentDo] = [], worked: AgentWorked = .unknown) {
        self.see = see; self.point = point; self.act = act; self.then = then; self.worked = worked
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
    public init(wish: String, todo: [Point]) { self.wish = wish; self.todo = todo }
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
    public init(end: End, say: String, view: AgentView?, changed: Bool) {
        self.end = end; self.say = say; self.view = view; self.changed = changed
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
    public init(text: String, jpeg: Data? = nil, closeUp: Data? = nil, stuck: Bool = false, over: Bool = false) {
        self.text = text; self.jpeg = jpeg; self.closeUp = closeUp; self.stuck = stuck; self.over = over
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
    /// One quiet look at the PC while it is the owner's turn, with no input. nil when it could not look.
    public var look: @MainActor () async -> AgentView?
    public init(
        begin: @escaping @MainActor (AgentJob) async -> AgentReply = { _ in AgentReply(text: "") },
        change: @escaping @MainActor (AgentJob) async -> AgentReply = { _ in AgentReply(text: "") },
        act: @escaping @MainActor (AgentStep, AgentJob) async -> AgentReply = { _, _ in AgentReply(text: "") },
        finish: @escaping @MainActor (String, Bool, AgentJob) async -> Void = { _, _, _ in },
        look: @escaping @MainActor () async -> AgentView? = { nil }
    ) {
        self.begin = begin; self.change = change; self.act = act; self.finish = finish; self.look = look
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
