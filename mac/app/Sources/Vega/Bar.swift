import SwiftUI
import VegaKit

struct Bar: View {
    @Bindable var model: Model
    var flat = false
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var onScreen = true
    /// A job was just done: the green sweep and the happy squint last about a second.
    @State private var celebrate = false
    @State private var doneAt: Date?
    @State private var doneCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.todoShown { todoList } else if model.showSteps, !model.steps.isEmpty { list }
            if let wish = model.watching { watchRow(wish) } else if let line = model.watchLine { watchEnded(line) }
            if model.talkOffer, model.hasLive { talkOfferCard }
            switch model.phase {
            case .missing(let text): missing(text)
            case .quick(let answer): quick(answer)
            case .approve(let say, let why): approve(say, why)
            case .question(let text): said(text, good: true, question: true)
            case .answer(let text, let good): said(text, good: good)
            case .idle: if !(model.talkOffer && model.hasLive), model.link != .none { helper }
            case .working: EmptyView()
            }
            HStack(spacing: 12) {
                EyesView(
                    gaze: model.gaze,
                    thinking: model.busy,
                    worried: isApproval,
                    listening: model.listening && !model.writing,
                    working: isWorking,
                    typing: isTyping,
                    happy: celebrate,
                    failed: state == .failed,
                    speaking: state == .speaking && !celebrate,
                    visible: onScreen
                )
                if model.talkLine != nil {
                    talkingRow
                } else if model.listening {
                    listening
                } else if model.writing {
                    writingRow
                } else if case .working(let what) = model.phase {
                    working(what)
                } else if isApproval {
                    decide
                } else {
                    field
                }
                sessionMenu
                if model.mayHide {
                    Button("Hide Vega", systemImage: "chevron.down") { model.hide() }
                        .labelStyle(.iconOnly).buttonStyle(IconButtonStyle(size: 13))
                        .help("Hide. Control-Option-Space brings me back.")
                        .accessibilityLabel("Hide Vega")
                }
            }
            .padding(.horizontal, 14).frame(height: 54)
        }
        .frame(width: 660)
        .modifier(Backing(flat: flat))
        .overlay { StateLight(state: state, level: stateLevel, celebrating: celebrate, sweepStart: doneAt, visible: onScreen) }
        .background { WindowProbe { onScreen = $0 }.allowsHitTesting(false) }
        .environment(\.colorScheme, .dark)
        .tint(BarPalette.mint)
        .animation(layoutAnimation, value: layoutKey)
        .onChange(of: isDone) { _, now in if now { doneCount += 1 } }
        .task(id: doneCount) { await applaud() }
        .onChange(of: micOn) { _, on in if !on { SoundLevel.microphone.quiet() } }
        .task(id: meterKey) { await meter() }
        .onExitCommand {
            if model.listening || model.writing { model.dropListening() }
            else if model.busy { model.stop() }
            else if model.talkLine != nil { model.endTalking() }
            else if model.watching != nil { model.stopWatchFromBar() }
            else { model.clear() }
        }
    }

    // MARK: What the state is

    private var isApproval: Bool { if case .approve = model.phase { true } else { false } }
    private var isQuestion: Bool { if case .question = model.phase { true } else { false } }

    private var isDone: Bool {
        switch model.phase {
        case .answer(_, let good): good
        case .quick: true
        default: false
        }
    }

    /// A step on the PC runs in "Do it" or "Show me"; in "Ask" the bar is only thinking.
    private var isWorking: Bool {
        guard case .working = model.phase else { return false }
        return model.runMode != .ask && !isApproval && !isQuestion && !model.listening && !model.writing
    }

    /// The person is typing into the field, so the eyes rest on it.
    private var isTyping: Bool { typing && !model.text.isEmpty }

    /// Vega's voice is heard: the live talk, or reading aloud on this Mac.
    private var speaking: Bool { model.speaking || SoundLevel.voice.level > 0.03 }

    /// What one look at the bar should say.
    private var state: BarState {
        if model.listening { return .listening }
        if model.writing { return .thinking }
        if isApproval || isQuestion { return .asking }
        if speaking { return .speaking }
        if let talk = model.talkLine {
            switch talk.state {
            case .connecting, .reconnecting: return .thinking
            case .ended: break
            case .listening: return .listening
            }
        }
        switch model.phase {
        case .idle: return .idle
        case .working: return model.runMode == .ask ? .thinking : .working
        case .answer(_, let good): return good ? .done : .failed
        case .quick: return .done
        case .missing: return .failed
        case .approve, .question: return .asking
        }
    }

    /// The level that brightens the edge light: the microphone while listening, Vega's voice while speaking.
    private var stateLevel: Double {
        switch state {
        case .listening: model.muted ? 0 : SoundLevel.microphone.level
        case .speaking: SoundLevel.voice.level
        default: 0
        }
    }

    // MARK: Sound levels

    /// The microphone is open: dictation, or a live talk, which keeps it open until the end.
    private var micOn: Bool { model.talkLine != nil || (model.listening && !model.writing) }

    /// Levels are stepped about 20 times a second, only while a microphone or a voice is on and the bar is on screen.
    private var watchLevels: Bool {
        onScreen && (micOn || SoundLevel.voice.active || SoundLevel.voice.level > 0.004)
    }

    private var meterKey: String { "\(watchLevels)-\(micOn)-\(SoundLevel.voice.active)" }

    private func meter() async {
        guard watchLevels else { return }
        while !Task.isCancelled {
            SoundLevel.microphone.tick()
            SoundLevel.voice.tick()
            try? await Task.sleep(for: BarMotion.levelStep)
        }
    }

    // MARK: Celebration and layout

    private func applaud() async {
        guard doneCount > 0 else { return }
        doneAt = .now
        withAnimation(still ? .easeInOut(duration: 0.15) : BarMotion.small) { celebrate = true }
        try? await Task.sleep(for: .seconds(LightMath.sweepSeconds))
        guard !Task.isCancelled else { return }
        celebrate = false
    }

    private var layoutAnimation: Animation { still ? .easeInOut(duration: 0.22) : BarMotion.layout }

    /// Everything that can change the bar's height or the shape of its rows: one spring animates them all.
    private var layoutKey: String {
        var parts: [String] = []
        if model.showSteps { parts.append("s\(model.steps.count)") }
        if !model.todo.isEmpty { parts.append("todo\(model.todo.count).\(model.todo.filter { $0.state == .working }.count).\(model.todoShown)") }
        if model.watching != nil { parts.append("watch") }
        if let line = model.watchLine { parts.append("watchline\(min(line.count, 200))") }
        if model.talkOffer, model.hasLive { parts.append("offer") }
        switch model.phase {
        case .missing(let text): parts.append("missing\(text.count)")
        case .quick(let answer): parts.append("quick\(answer.title.count).\(answer.text?.count ?? 0).\(answer.buttons.count)")
        case .approve(let say, let why): parts.append("approve\(say.count).\(why.count)")
        case .question(let text): parts.append("ask\(text.count)")
        case .answer(let text, let good): parts.append("answer\(good).\(min(text.count, 500))")
        case .idle:
            switch model.link {
            case .none: parts.append("")
            case .offered: parts.append("helper-offered")
            case .asking: parts.append("helper-asking")
            }
        case .working: parts.append("working")
        }
        if model.talkLine != nil {
            parts.append("talk-\(model.speaking)-\(model.muted)")
        } else if model.listening {
            parts.append("listening")
        } else if model.writing {
            parts.append("writing")
        } else if case .working = model.phase {
            parts.append("row-working")
        } else if isApproval {
            parts.append("decide")
        } else {
            parts.append("field-\(model.mode.rawValue)-\(isQuestion)-\(model.hasLive)")
        }
        if model.mayHide { parts.append("hide") }
        return parts.joined(separator: "|")
    }

    // MARK: Rows

    /// What is left for the session: a quiet menu beside the other controls.
    private var sessionMenu: some View {
        Menu {
            Button("Forget This Session") { model.forgetSession() }
                .disabled(model.busy)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.84))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.10), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    private var field: some View {
        HStack(spacing: 10) {
            answerField(isQuestion ? "Your answer" : prompt)
            Button("Talk", systemImage: "mic") { model.listen() }
                .labelStyle(.iconOnly).buttonStyle(IconButtonStyle(size: 16))
                .help("Talk. Or hold Control-Option-Space, from anywhere.")
                .accessibilityLabel("Talk")
            if model.mode != .ask, model.hasLive {
                Button("Talk with Vega", systemImage: "waveform") { model.startTalking() }
                    .labelStyle(.iconOnly).buttonStyle(IconButtonStyle(size: 15))
                    .help("A real conversation. I listen until you end it.")
                    .accessibilityLabel("Talk with Vega")
            }
            if isQuestion {
                Button("Stop") { model.stop() }.buttonStyle(QuietButton()).accessibilityLabel("Stop")
            } else {
                ModePicker(mode: $model.mode)
            }
        }
    }

    private func answerField(_ hint: String) -> some View {
        // The title names the field for VoiceOver; the prompt is the readable placeholder over the dark backing.
        TextField(hint, text: $model.text, prompt: Text(hint).foregroundStyle(BarPalette.secondaryText))
            .textFieldStyle(.plain).font(.system(size: 16))
            .focused($typing).onSubmit(model.submit)
            .onAppear { typing = true }
    }

    private var prompt: String {
        switch model.mode {
        case .pc: "What should I do on your PC?"
        case .show: "What should I show you?"
        case .ask: "Ask about Antcloud or your stream"
        }
    }

    private var listening: some View {
        HStack(spacing: 10) {
            WaveformView(level: .microphone)
            Text(model.heardWords.isEmpty ? "I'm listening" : model.heardWords).font(.system(size: 16))
                .foregroundStyle(model.heardWords.isEmpty ? AnyShapeStyle(BarPalette.secondaryText) : AnyShapeStyle(BarPalette.primary))
                .lineLimit(1).truncationMode(.head)
            Spacer(minLength: 8)
            Button("Done") { model.endListening() }.buttonStyle(MainButton()).accessibilityLabel("Done")
        }
    }

    private var writingRow: some View {
        HStack(spacing: 10) {
            Text("Writing it down").font(.system(size: 16)).foregroundStyle(BarPalette.secondaryText).lineLimit(1)
            Spacer(minLength: 8)
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Button("Cancel") { model.dropListening() }.buttonStyle(QuietButton()).accessibilityLabel("Cancel")
        }
    }

    private func working(_ what: String) -> some View {
        HStack(spacing: 10) {
            StepIcon(kind: StepKind.of(what))
            StepLabel(text: what)
            if model.runMode == .pc { Text("Move the mouse in the stream to stop").font(.system(size: 12)).foregroundStyle(BarPalette.secondaryText).lineLimit(1).fixedSize() }
            Button("Stop") { model.stop() }.buttonStyle(QuietButton()).accessibilityLabel("Stop")
            if model.runMode == .show {
                Button("Next") { model.next() }.buttonStyle(QuietButton()).help("When you have done it and I didn't notice")
                    .accessibilityLabel("Next")
            }
        }
    }

    /// True while Vega's voice is the one on the waveform in a live talk.
    private var voiceOnWave: Bool { speaking }

    /// True while Vega speaks: the newest end of the sentence stays in sight, in mint.
    private var talkLineText: TalkWords.Line {
        guard let talk = model.talkLine else { return TalkWords.Line(text: "", vega: false, quiet: true) }
        return TalkWords.line(
            speaking: model.speaking, said: talk.said, state: talk.state, heard: talk.heard,
            muted: model.muted, asking: isQuestion || isApproval
        )
    }

    private var stepOnRow: Bool { if case .working = model.phase { true } else { false } }

    @ViewBuilder private var talkingRow: some View {
        HStack(spacing: 6) {
            WaveformView(level: voiceOnWave ? .voice : .microphone, voice: voiceOnWave, muted: !voiceOnWave && model.muted, short: stepOnRow || isQuestion)
            if isQuestion {
                answerField("Your answer").layoutPriority(0)
                Button("Stop") { model.stop() }.buttonStyle(QuietButton()).accessibilityLabel("Stop")
                    .fixedSize().layoutPriority(1)
            } else if isApproval {
                Spacer(minLength: 4)
                Button("Stop here") { model.stopHere() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).accessibilityLabel("Stop here")
                    .fixedSize().layoutPriority(1)
                // Not the return key: nobody should approve by typing on.
                Button("Go ahead") { model.goAhead() }.buttonStyle(MainButton()).accessibilityLabel("Go ahead")
                    .fixedSize().layoutPriority(1)
            } else if case .working(let what) = model.phase {
                StepIcon(kind: StepKind.of(what))
                StepLabel(text: what)
                Button("Stop") { model.stop() }.buttonStyle(QuietButton()).accessibilityLabel("Stop")
                    .fixedSize().layoutPriority(1)
                if model.runMode == .show {
                    Button("Next") { model.next() }.buttonStyle(QuietButton()).help("When you have done it and I didn't notice")
                        .accessibilityLabel("Next").fixedSize().layoutPriority(1)
                }
            } else {
                let line = talkLineText
                Text(line.text).font(.system(size: 16))
                    .foregroundStyle(line.vega ? AnyShapeStyle(BarPalette.mintText) : (line.quiet ? AnyShapeStyle(BarPalette.secondaryText) : AnyShapeStyle(BarPalette.primary)))
                    .lineLimit(1).truncationMode(.head)
                    .contentTransition(.opacity)
                    .layoutPriority(0)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                // The noise icon sits apart from the mute button, so the two are never mixed up.
                NoiseButton().padding(.trailing, 8)
                MuteButton(
                    muted: model.muted,
                    shortcut: model.muteShortcut,
                    attention: model.muted && (isQuestion || isApproval),
                    action: { model.toggleMute() }
                )
                Button("End") { model.endTalking() }.buttonStyle(MainButton()).accessibilityLabel("End")
            }
            .fixedSize()
            .layoutPriority(2)
        }
    }

    /// A quiet line that says what is watched, with a way to stop it. VoiceOver reads it.
    private func watchRow(_ wish: WatchWish) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "eye").font(.system(size: 12, weight: .medium))
                .foregroundStyle(BarPalette.secondaryText).accessibilityHidden(true)
            Text("Watching: \(wish.what)").font(.system(size: 12))
                .foregroundStyle(BarPalette.secondaryText).lineLimit(1)
            Spacer(minLength: 8)
            Button("Stop watching") { model.stopWatchFromBar() }
                .buttonStyle(QuietButton()).accessibilityLabel("Stop watching")
                .help("Stop watching the PC's screen")
        }
        .padding(.horizontal, 20).padding(.top, 10)
    }

    /// The last words of a watch that ended, quiet under the steps.
    private func watchEnded(_ line: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "eye").font(.system(size: 12, weight: .medium))
                .foregroundStyle(BarPalette.secondaryText).accessibilityHidden(true)
            Text(line).font(.system(size: 12))
                .foregroundStyle(BarPalette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 10)
    }

    private var talkOfferCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Talk with Vega").font(.system(size: 14, weight: .medium))
                Text(model.talkCardText)
                    .font(.system(size: 12)).foregroundStyle(BarPalette.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Not now") { model.skipTalk() }.buttonStyle(QuietButton()).accessibilityLabel("Not now")
            Button("Start talking") { model.agreeTalking() }.buttonStyle(MainButton()).accessibilityLabel("Start talking")
        }
        .padding(.horizontal, 20).padding(.top, 16)
    }

    private var decide: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Stop here") { model.stopHere() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).accessibilityLabel("Stop here")
            // Not the return key: nobody should approve by typing on.
            Button("Go ahead") { model.goAhead() }.buttonStyle(MainButton()).accessibilityLabel("Go ahead")
        }
    }

    private func approve(_ say: String, _ why: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(say).font(.system(size: 16, weight: .semibold))
            Text(why).font(.system(size: 13)).foregroundStyle(BarPalette.secondaryText)
            if let mutedLine = TalkWords.status(muted: model.muted, asking: true) {
                Text(mutedLine).font(.system(size: 13, weight: .semibold)).foregroundStyle(BarPalette.amber)
            }
            if model.aloud, !model.muted {
                Text("No need to click: say “yes” or “no”.").font(.system(size: 13, weight: .medium)).foregroundStyle(BarPalette.mint)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20).padding(.top, 16)
    }

    private func said(_ text: String, good: Bool, question: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView { Text(text).font(.system(size: 15)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
            if question, let mutedLine = TalkWords.status(muted: model.muted, asking: true) {
                Text(mutedLine).font(.system(size: 13, weight: .semibold)).foregroundStyle(BarPalette.amber)
            }
            if !model.steps.isEmpty || !model.todo.isEmpty {
                let count = model.todo.isEmpty ? model.steps.count : model.todo.count
                let label = model.showSteps ? "Hide the steps" : count == 1 ? "Show what I did, 1 step" : "Show what I did, \(count) steps"
                Button { model.showSteps.toggle() } label: {
                    Text(label)
                }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(BarPalette.mintText).accessibilityLabel(label)
            }
        }
        .padding(.horizontal, 20).padding(.top, 16)
        .foregroundStyle(good ? AnyShapeStyle(BarPalette.primary) : AnyShapeStyle(BarPalette.warmText))
    }

    /// A service and its key are missing: one sentence and the way to the settings.
    private func missing(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(BarPalette.warmText)
            Spacer(minLength: 8)
            Button("Open Settings") { model.openSettings() }.buttonStyle(MainButton()).accessibilityLabel("Open Settings")
        }
        .padding(.horizontal, 20).padding(.top, 16)
    }

    /// What the app itself knows, answered at once: a title, a text and up to two buttons.
    private func quick(_ answer: QuickAnswer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(answer.title).font(.system(size: 15, weight: .semibold))
            if let text = answer.text, !text.isEmpty {
                Text(text).font(.system(size: 14)).foregroundStyle(BarPalette.secondaryText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !answer.buttons.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(answer.buttons.enumerated()), id: \.offset) { index, title in
                        if index == 0 {
                            Button(title) { model.quickButton(index) }.buttonStyle(MainButton()).accessibilityLabel(title)
                        } else {
                            Button(title) { model.quickButton(index) }.buttonStyle(QuietButton()).accessibilityLabel(title)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 16)
    }

    private var list: some View {
        let running: Bool = if case .working = model.phase { !isApproval && !isQuestion } else { false }
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(model.steps.enumerated()), id: \.element.id) { n, line in
                    HStack(alignment: .center, spacing: 8) {
                        StepMarkView(mark: StepMarks.mark(index: n, count: model.steps.count, refused: line.refused, running: running))
                        Text("\(n + 1)").monospacedDigit().foregroundStyle(BarPalette.secondaryText).frame(width: 18, alignment: .trailing)
                        Text(line.refused ? "Not done. \(line.text)" : line.text)
                            .foregroundStyle(line.refused ? AnyShapeStyle(BarPalette.warmText) : AnyShapeStyle(BarPalette.primary))
                    }
                }
            }
            .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20).padding(.top, 16)
    }

    /// The to-do list of the live voice's job, in the place and style of the step list.
    private var todoList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(model.todo.enumerated()), id: \.offset) { n, point in
                    HStack(alignment: .center, spacing: 8) {
                        TodoMark(state: point.state)
                        Text("\(n + 1)").monospacedDigit().foregroundStyle(BarPalette.secondaryText).frame(width: 18, alignment: .trailing)
                        Text(point.text)
                            .foregroundStyle(point.state == .done ? AnyShapeStyle(BarPalette.secondaryText) : AnyShapeStyle(BarPalette.primary))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(point.text), \(AgentRun.stateWords(point.state))")
                }
            }
            .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20).padding(.top, 16)
    }

    private var helper: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.link == .asking ? "Say yes on your PC" : "Your PC can help me").font(.system(size: 14, weight: .medium))
                Text(model.link == .asking ? "A small box there asks whether I may." : "Its helper opens apps, folders and settings at once, without the mouse.")
                    .font(.system(size: 12)).foregroundStyle(BarPalette.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.link == .asking { ProgressView().controlSize(.small) } else {
                Button("Not now") { model.skipHelper() }.buttonStyle(QuietButton()).accessibilityLabel("Not now")
                Button("Connect") { model.connectHelper() }.buttonStyle(MainButton()).accessibilityLabel("Connect")
            }
        }
        .padding(.horizontal, 20).padding(.top, 16)
    }
}

/// The live talk's words: what the row says while the microphone is muted, and when Vega waits for an answer.
enum TalkWords {
    static let mutedLine = "Muted, I can't hear you"
    static let mutedAsking = "Muted. Unmute to answer her"

    struct Line: Equatable {
        var text: String
        var vega: Bool
        var quiet: Bool
    }

    /// The warning over a question or an approval, or the row's muted line.
    static func status(muted: Bool, asking: Bool) -> String? {
        guard muted else { return nil }
        return asking ? mutedAsking : mutedLine
    }

    /// Vega's words while she speaks, the person's while they are heard, otherwise the talk's state.
    static func line(speaking: Bool, said: String, state: Conversation.State, heard: String, muted: Bool, asking: Bool = false) -> Line {
        if asking, muted { return Line(text: mutedAsking, vega: false, quiet: true) }
        if speaking, !said.isEmpty { return Line(text: said, vega: true, quiet: false) }
        if muted {
            switch state {
            case .connecting, .listening, .reconnecting: return Line(text: mutedLine, vega: false, quiet: true)
            case .ended(let why): return Line(text: why ?? "", vega: false, quiet: true)
            }
        }
        switch state {
        case .connecting, .reconnecting: return Line(text: "Connecting", vega: false, quiet: true)
        case .listening:
            let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            return heard.isEmpty
                ? Line(text: "I'm listening", vega: false, quiet: true)
                : Line(text: heard, vega: false, quiet: false)
        case .ended(let why): return Line(text: why ?? "", vega: false, quiet: true)
        }
    }
}

/// The mute button's words, its VoiceOver name and the announcement for the shortcut.
enum MuteWords {
    static func title(muted: Bool) -> String { muted ? "Unmute" : "Mute" }
    static func symbol(muted: Bool) -> String { muted ? "mic.slash.fill" : "mic.fill" }
    static func label(muted: Bool) -> String { muted ? "Unmute microphone" : "Mute microphone" }
    /// The key is named only when macOS really gave the shortcut to us.
    static func help(muted: Bool, shortcut: Bool) -> String {
        let word = title(muted: muted)
        return shortcut ? "\(word) (Control-Option-M)" : word
    }
    static func announcement(muted: Bool) -> String { muted ? "Microphone muted" : "Microphone on" }
}

/// A to-do point's mark: the tick of a finished step, the dots of the one being worked on, an empty ring for one still to do.
private struct TodoMark: View {
    let state: AgentJob.State

    var body: some View {
        if state == .open {
            Image(systemName: "circle").font(.system(size: 7, weight: .semibold))
                .foregroundStyle(BarPalette.secondaryText).frame(width: 14, height: 14)
        } else if state == .left {
            Image(systemName: "minus").font(.system(size: 7, weight: .semibold))
                .foregroundStyle(BarPalette.secondaryText).frame(width: 14, height: 14)
        } else {
            StepMarkView(mark: state == .done ? .done : .current)
        }
    }
}

/// The bar's body: macOS 26 glass with the existing dark ink backing under it, and a thin inner highlight. The window itself
/// casts the shadow: one drawn here would be cut off square at the window's edge.
/// Reduce Transparency and flat pictures get the solid ink instead of glass.
private struct Backing: ViewModifier {
    let flat: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        let opaque = flat || solid
        content
            .modifier(Glass(clear: opaque, shape: shape))
            .background {
                shape.fill(opaque ? BarPalette.ink.color : BarPalette.ink.opacity(BarPalette.backingAlpha))
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(opaque ? 0.10 : 0.26), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
    }
}

/// Glass behind the content, only where the backing keeps every word readable and transparency is wanted.
private struct Glass<S: Shape>: ViewModifier {
    let clear: Bool
    let shape: S

    @ViewBuilder func body(content: Content) -> some View {
        if clear { content } else { content.glassEffect(.regular.tint(BarPalette.ink.opacity(0.55)), in: shape) }
    }
}
