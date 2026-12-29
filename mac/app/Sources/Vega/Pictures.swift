#if DEBUG
import AppKit
import SwiftUI
import VegaKit

/// `--pictures <folder>`: every state of the bar as a PNG, without showing a window. Glass is drawn flat.
@MainActor
enum Pictures {
    static func draw(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let steps = ["Open Settings", "Open the Display page", "Switch on Night light", "Close Settings"]
        let google = supply("Google"), openai = supply("OpenAI")
        let all: [(String, Supply, (Model) -> Void)] = [
            ("1-idle", google, { $0.pretend(.idle) }),
            ("2-typed", google, { $0.pretend(.idle, text: "Open Steam and install Tidebreaker") }),
            ("3-working", google, { $0.pretend(.working("Open the Display page"), gaze: CGPoint(x: 0.8, y: -0.7)) }),
            ("4-approve", google, { $0.pretend(.approve("Buy Glass Harbor for ₹899", why: "This can cost money.")) }),
            ("5-question", google, { $0.pretend(.question("There are two games called Harbor. Do you mean Harbor Lights or Glass Harbor?")) }),
            ("6-done", google, { $0.pretend(.answer("Night light is on.", good: true), steps: steps) }),
            ("7-steps", google, { $0.pretend(.answer("Night light is on.", good: true), steps: steps, open: true) }),
            ("8-failed", google, { $0.pretend(.answer("Start your PC in Antcloud first, then ask me again.", good: false)) }),
            ("9-ask", google, { $0.pretend(.answer("Your delay is fine. Some data gets lost on the way, so sit nearer to the router or use a cable. A lighter picture helps too: try 60 fps on the Picture page.", good: true), mode: .ask) }),
            ("10-missing", google, { $0.pretend(.missing("Add a service and its key first. Then I can use your PC.")) }),
            ("11-quick", google, { $0.pretend(.quick(QuickAnswer(title: "You have 3 h left", text: "Until 30 Dec.", buttons: ["Start PC", "Stop PC"]))) }),
            ("12-quick-one", google, { $0.pretend(.quick(QuickAnswer(title: "You have 3 h left", text: "Until 30 Dec.", buttons: ["Start PC"]))) }),
            ("13-listening", google, { $0.pretend(.idle, heard: "open Steam and tell me which games are") }),
            ("14-listening-service", google, { $0.pretend(.idle, heard: "") }),
            ("15-writing", google, { $0.pretend(.idle, writing: true) }),
            ("16-helper", google, { $0.pretend(.idle, link: .offered) }),
            ("17-helper-asks", google, { $0.pretend(.idle, link: .asking) }),
            ("18-show", google, { $0.pretend(.working("Click the search box"), gaze: CGPoint(x: -0.6, y: 0.8), mode: .show) }),
            ("19-talk-card-google", google, { $0.pretend(.idle, offerTalk: true) }),
            ("20-talk-card-openai", openai, { $0.pretend(.idle, offerTalk: true) }),
            ("21-talk-connecting", google, { $0.pretend(.idle, talk: TalkPretend(state: .connecting)) }),
            ("22-talk-listening", google, { $0.pretend(.idle, talk: TalkPretend(state: .listening)) }),
            ("23-talk-heard", google, { $0.pretend(.idle, talk: TalkPretend(state: .listening, heard: "open Steam and tell me which games are")) }),
            ("24-talk-said", google, { $0.pretend(.idle, talk: TalkPretend(state: .listening, said: "Sure. I'll open Settings, turn on the night light, and then close the window so your screen is easier to look at in the evening.", speaking: true)) }),
            ("25-talk-muted", google, { $0.pretend(.idle, talk: TalkPretend(state: .listening, muted: true)) }),
            ("26-talk-working", google, { $0.pretend(.working("Open the Display page"), gaze: CGPoint(x: 0.8, y: -0.7), talk: TalkPretend(state: .listening)) }),
            ("27-talk-approve", google, { $0.pretend(.approve("Buy Glass Harbor for ₹899", why: "This can cost money."), talk: TalkPretend(state: .listening)) }),
        ]
        let mark = Pointer.Mark()
        mark.size = CGSize(width: 648, height: 200)
        mark.at = CGPoint(x: 180, y: 100)
        mark.label = "Double-click"
        save(MarkView(mark: mark).frame(width: 648, height: 200).background(LinearGradient(colors: [.white, .black], startPoint: .leading, endPoint: .trailing)), as: "28-pointer", in: folder)
        for (name, base, set) in all {
            let model = Model(supply: base)
            set(model)
            save(Bar(model: model, flat: true).padding(24).background(Color(red: 0.12, green: 0.22, blue: 0.32)), as: name, in: folder)
        }
    }

    /// A made-up setup with one service, for the names and the talk card in the pictures.
    private static func supply(_ company: String) -> Supply {
        let address = company == "OpenAI" ? "https://api.openai.com/v1" : "https://generativelanguage.googleapis.com/v1beta"
        let service = VegaService(id: "pictures", name: "My service", format: .openai, address: address)
        let settings = VegaSettings(
            enabled: true,
            services: [service],
            brain: ModelPick(service: "pictures", model: "model"),
            live: LiveChoice(on: true, pick: ModelPick(service: "pictures", model: "live"))
        )
        return Supply(settings: settings, keys: VegaKeys())
    }

    private static func save(_ what: some View, as name: String, in folder: URL) {
        let view = NSHostingView(rootView: what)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 648, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        view.frame.size = view.fittingSize
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: name + ".png"))
    }
}
#endif
