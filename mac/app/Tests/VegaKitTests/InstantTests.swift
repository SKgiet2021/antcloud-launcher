import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let scrolls: [(String, Bool, Int)] = [
    ("scroll up", false, 5),
    ("scroll down", true, 5),
    ("scroll up a bit", false, 2),
    ("scroll down a little", true, 2),
    ("scroll down a little bit", true, 2),
    ("scroll down a lot", true, 15),
    ("scroll down 3", true, 3),
    ("scroll up 12", false, 12),
    ("neeche scroll karo", true, 5),
    ("नीचे स्क्रॉल करो", true, 5),
    ("upar scroll karo", false, 5),
    ("ऊपर स्क्रॉल करो", false, 5),
    ("thoda neeche scroll karo", true, 2),
    ("neeche thoda scroll karo", true, 2),
    ("thoda scroll down karo", true, 2),
    ("bahut neeche scroll karo", true, 15),
    ("नीचे थोड़ा स्क्रॉल करो", true, 2),
    ("थोड़ा नीचे स्क्रॉल करो", true, 2),
    ("बहुत ऊपर स्क्रॉल करो", false, 15),
    ("neeche 3 scroll karo", true, 3),
]

private let commands: [(String, String)] = [
    ("next tab", "ctrl+tab"),
    ("previous tab", "ctrl+shift+tab"),
    ("new tab", "ctrl+t"),
    ("अगला टैब", "ctrl+tab"),
    ("नया टैब", "ctrl+t"),
    ("zoom in", "ctrl+="),
    ("zoom out", "ctrl+-"),
    ("reset zoom", "ctrl+0"),
    ("go back", "alt+left"),
    ("go forward", "alt+right"),
    ("refresh", "f5"),
    ("reload", "f5"),
    ("copy", "ctrl+c"),
    ("paste", "ctrl+v"),
    ("select all", "ctrl+a"),
    ("undo", "ctrl+z"),
    ("redo", "ctrl+y"),
    ("page up", "pageup"),
    ("page down", "pagedown"),
    ("go to the top", "ctrl+home"),
    ("go to the bottom", "ctrl+end"),
    ("open the start menu", "win"),
    ("ज़ूम इन", "ctrl+="),
    ("वापस जाओ", "alt+left"),
    ("सब चुनो", "ctrl+a"),
    ("पेज डाउन", "pagedown"),
    ("स्टार्ट मेनू खोलो", "win"),
]

private let presses: [(String, String)] = [
    ("press ctrl+s", "ctrl+s"),
    ("press Ctrl + Shift + S", "ctrl+shift+s"),
    ("press shift+tab", "shift+tab"),
    ("press alt+tab", "alt+tab"),
    ("press f4", "f4"),
    ("press a", "a"),
    ("press tab", "tab"),
    ("press up", "up"),
    ("press ctrl+l", "ctrl+l"),
    ("ctrl+c dabao", "ctrl+c"),
    ("ctrl+v दबाओ", "ctrl+v"),
]

private let refusals: [String] = [
    "click the red button",
    "scroll down and open Steam",
    "scroll down until you see price",
    "scroll down and click",
    "click",
    "type hello",
    "close tab",
    "close window",
    "open Steam",
    "open notepad",
    "scroll sideways",
    "scroll down slightly",
    "scroll down by 3",
    "scroll down twice",
    "scroll down 3 notches",
    "scroll down 25",
    "scroll down 0",
    "scroll down 3.5",
    "scroll up a little then click",
    "go back to Steam",
    "refresh and click",
    "new tab and open Steam",
    "copy that text",
    "open the start menu and type Steam",
    "press enter",
    "press space",
    "press delete",
    "press backspace",
    "press win",
    "press escape",
    "press alt+f4",
    "press ctrl+w",
    "press ctrl+shift+w",
    "press ctrl+alt+delete",
    "press ctrl+alt+a",
    "press win+e",
    "press win+l",
    "press nonsense",
    "press",
    "scroll",
    "more",
    "again",
    "aur",
    "और",
    "a little more",
    "scroll down please click",
    "zoom in then click",
    "page",
    "press enter please",
    "press alt+f4 please",
    "scroll down, click",
    "hey vega click the red button",
]

@Test func scrollSentences() {
    for (text, down, notches) in scrolls {
        guard let step = Instant.step(for: text) else { Issue.record("no step for \(text)"); continue }
        #expect(step.move == .scroll(CGPoint(x: 0.5, y: 0.5), down: down, notches: notches), "\(text)")
        #expect(step.risk == nil, "\(text)")
        #expect(step.say == (down ? "Scrolling down" : "Scrolling up"), "\(text)")
        #expect(Guard.check(step) == .go, "\(text)")
    }
}

@Test func commandSentences() {
    for (text, keys) in commands + presses {
        guard let step = Instant.step(for: text) else { Issue.record("no step for \(text)"); continue }
        #expect(step.move == .press(KeyPress(keys)!), "\(text)")
        #expect(step.risk == nil, "\(text)")
        #expect(!step.say.isEmpty, "\(text)")
        #expect(Guard.check(step) == .go, "\(text)")
    }
}

@Test(arguments: [
    "please scroll down", "can you scroll down?", "hey vega, scroll down!", "scroll down now",
    "scroll down for me", "scroll down please now", "कृपया नीचे स्क्रॉल करो", "SCROLL UP A LOT",
])
func politeEndsAreDropped(_ text: String) throws {
    let step = try #require(Instant.step(for: text))
    guard case .scroll(let point, let down, let notches) = step.move else { Issue.record("not a scroll: \(text)"); return }
    #expect(point == CGPoint(x: 0.5, y: 0.5))
    #expect(down == !text.lowercased().contains("scroll up"), "\(text)")
    #expect(notches == (text.lowercased().contains("lot") ? 15 : 5), "\(text)")
    #expect(step.risk == nil && Guard.check(step) == .go)
}

@Test func wholeSentenceOrNothing() {
    for text in refusals {
        #expect(Instant.step(for: text) == nil, "should go to the model: \(text)")
    }
}

@Test func repeatsOnlyAfterARecentScroll() throws {
    let t = Date(timeIntervalSince1970: 1000)
    let last = Instant.Last(step: try #require(Instant.step(for: "scroll down 5", now: t)), at: t)
    func check(_ text: String, _ seconds: TimeInterval, _ notches: Int?, down: Bool = true) throws {
        let got = Instant.step(for: text, after: last, now: t.addingTimeInterval(seconds))
        if let notches {
            let step = try #require(got, "\(text) at \(seconds)s")
            #expect(step.move == .scroll(CGPoint(x: 0.5, y: 0.5), down: down, notches: notches), "\(text) at \(seconds)s")
            #expect(step.risk == nil && Guard.check(step) == .go)
        } else {
            #expect(got == nil, "\(text) at \(seconds)s")
        }
    }
    try check("again", 0, 5)
    try check("more", 14.9, 5)
    try check("aur", 10, 5)
    try check("और", 10, 5)
    try check("a little more", 1, 2)
    try check("थोड़ा और", 5, 2)
    try check("more", 15, nil)
    try check("a little more", 15.1, nil)
    try check("again", 30, nil)
    #expect(Instant.step(for: "more", after: nil, now: t) == nil)

    let one = Instant.Last(step: try #require(Instant.step(for: "scroll up 1", now: t)), at: t)
    let little = try #require(Instant.step(for: "a little more", after: one, now: t.addingTimeInterval(1)))
    #expect(little.move == .scroll(CGPoint(x: 0.5, y: 0.5), down: false, notches: 1))

    let up = Instant.Last(step: try #require(Instant.step(for: "scroll up 10", now: t)), at: t)
    let half = try #require(Instant.step(for: "a little more", after: up, now: t.addingTimeInterval(2)))
    #expect(half.move == .scroll(CGPoint(x: 0.5, y: 0.5), down: false, notches: 5))

    let copied = Instant.Last(step: try #require(Instant.step(for: "copy", now: t)), at: t)
    #expect(Instant.step(for: "again", after: copied, now: t.addingTimeInterval(1)) == nil)
}

@Test func guardAllowsEveryInstantStep() throws {
    let t = Date(timeIntervalSince1970: 2000)
    let last = Instant.Last(step: try #require(Instant.step(for: "scroll down", now: t)), at: t)
    let all = scrolls.map(\.0) + commands.map(\.0) + presses.map(\.0)
        + ["a little more", "more", "again", "aur", "और", "थोड़ा और"]
    for text in all {
        let step = try #require(Instant.step(for: text, after: last, now: t.addingTimeInterval(1)), "\(text)")
        #expect(Guard.check(step) == .go, "\(text) gave \(Guard.check(step))")
    }
}

@Test func questionsAboutTheScreenNeedALook() {
    for yes in ["what is on my screen right now?", "What\u{2019}s on the screen", "read this page", "what am I looking at", "translate the text on this page", "who is that on my screen?"] {
        #expect(Instant.asksAboutScreen(yes), "\(yes)")
    }
    for no in ["my screen is black", "what is the resolution of my screen", "why is the picture on my screen blurry", "how much time do I have left", "what is the shortcut for full screen", "open notepad"] {
        #expect(!Instant.asksAboutScreen(no), "\(no)")
    }
}

@Test func soundGoesToTheHelper() {
    #expect(Instant.sound(for: "mute")?.command == Command(act: "mute", on: true))
    #expect(Instant.sound(for: "Unmute please")?.command == Command(act: "mute", on: false))
    #expect(Instant.sound(for: "set the volume to 30%")?.command == Command(act: "set_volume", percent: 30))
    #expect(Instant.sound(for: "volume 100")?.command == Command(act: "set_volume", percent: 100))
    for no in ["volume 300", "mute the microphone", "mute discord", "volume up", "no sound"] { #expect(Instant.sound(for: no) == nil, "\(no)") }
    // The stream's server would type letters for these.
    for key in ["mute", "volumeup"] { #expect(KeyPress(key) == nil) }
}
