import AppIntents
import Foundation
import AntcloudKit

struct StartPCIntent: AppIntent {
    static let title: LocalizedStringResource = "Start my PC"
    static let description = IntentDescription("Starts your Antcloud PC.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await PCIntentRuntime.shared.start()
        return .result(dialog: IntentDialog(stringLiteral: reply.message))
    }
}

struct TurnOffPCIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn off my PC"
    static let description = IntentDescription("Turns off your Antcloud PC after asking first.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let onSince: Date?
        switch await PCIntentRuntime.shared.stopStep() {
        case .reply(let reply):
            return .result(dialog: IntentDialog(stringLiteral: reply.message))
        case .ask(let since):
            onSince = since
        }

        do {
            let confirmation: Any
            if #available(macOS 15, *) {
                confirmation = try await requestConfirmation(
                    actionName: .turnOff,
                    dialog: IntentDialog(stringLiteral: PCMessage.stopQuestion)
                )
            } else {
                confirmation = try await requestConfirmation(
                    result: .result(dialog: IntentDialog(stringLiteral: PCMessage.stopQuestion)),
                    confirmationActionName: .turnOff,
                    showPrompt: true
                )
            }
            if let confirmed = confirmation as? Bool, !confirmed {
                return .result(dialog: IntentDialog(stringLiteral: PCMessage.nothingStopped))
            }
        } catch {
            return .result(dialog: IntentDialog(stringLiteral: PCMessage.nothingStopped))
        }

        let reply = await PCIntentRuntime.shared.stopConfirmed(onSince: onSince)
        return .result(dialog: IntentDialog(stringLiteral: reply.message))
    }
}

struct OpenStreamIntent: AppIntent {
    static let title: LocalizedStringResource = "Open the stream"
    static let description = IntentDescription("Opens your Antcloud stream.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await PCIntentRuntime.shared.openStream()
        return .result(dialog: IntentDialog(stringLiteral: reply.message))
    }
}

struct PCStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "How is my PC"
    static let description = IntentDescription("Tells you if your Antcloud PC is off, starting, or on.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await PCIntentRuntime.shared.status()
        return .result(dialog: IntentDialog(stringLiteral: reply.message))
    }
}

struct AntcloudShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartPCIntent(),
            phrases: ["Start my PC in \(.applicationName)"],
            shortTitle: "Start my PC",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: TurnOffPCIntent(),
            phrases: ["Turn off my PC in \(.applicationName)"],
            shortTitle: "Turn off my PC",
            systemImageName: "power"
        )
        AppShortcut(
            intent: OpenStreamIntent(),
            phrases: ["Open the stream in \(.applicationName)"],
            shortTitle: "Open the stream",
            systemImageName: "display"
        )
        AppShortcut(
            intent: PCStatusIntent(),
            phrases: ["How is my PC in \(.applicationName)"],
            shortTitle: "How is my PC",
            systemImageName: "questionmark.circle"
        )
    }
}
