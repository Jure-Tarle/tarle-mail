import AppIntents
import Observation

/// What Siri or a shortcut asked the app to do. The intents hand it over inside the process, not through a URL, so no
/// web page or other app can put a question into the assistant this way. ``MainTabView`` takes it and clears it.
@MainActor
@Observable
final class IntentHandoff {
    enum Request: Equatable {
        /// Opens the assistant; a question is sent at once.
        case ask(String?)
        /// Opens a new mail in "Write with AI"; an instruction is written at once.
        case write(String?)
        /// Opens a reply to the mail that is open (or the next one the user opens) in "Write with AI".
        case reply(String?)
    }

    static let shared = IntentHandoff()

    private(set) var pending: Request?

    func hand(_ request: Request) {
        pending = request
    }

    /// Asked to reply but no mail is open: the request waits for the next mail the user opens.
    private(set) var waitsForMail = false

    func wait() {
        waitsForMail = true
    }

    func take() -> Request? {
        waitsForMail = false
        defer { pending = nil }
        return pending
    }
}

struct AskAssistantIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask the Assistant"
    static let description = IntentDescription("Asks the Tarle Mail assistant about your mail. It never sends without your review.")
    static let openAppWhenRun = true

    @Parameter(title: "Question", requestValueDialog: "What do you want to know?")
    var question: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentHandoff.shared.hand(.ask(Self.cleaned(question)))
        return .result()
    }

    static func cleaned(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(4_000))
    }
}

struct WriteMailIntent: AppIntent {
    static let title: LocalizedStringResource = "Write a Mail with AI"
    static let description = IntentDescription("Opens a new mail and writes it from what you say. Nothing is sent until you send it.")
    static let openAppWhenRun = true

    @Parameter(title: "What should the mail say?", requestValueDialog: "What should the mail say?")
    var instruction: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentHandoff.shared.hand(.write(AskAssistantIntent.cleaned(instruction)))
        return .result()
    }
}

struct ReplyWithAIIntent: AppIntent {
    static let title: LocalizedStringResource = "Reply with AI"
    static let description = IntentDescription(
        "Answers the mail that is open in Tarle Mail, written from what you say. Nothing is sent until you send it.")
    static let openAppWhenRun = true

    @Parameter(title: "What should the reply say?", requestValueDialog: "What should the reply say?")
    var instruction: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentHandoff.shared.hand(.reply(AskAssistantIntent.cleaned(instruction)))
        return .result()
    }
}

struct TarleMailShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskAssistantIntent(),
            phrases: ["Ask \(.applicationName)", "Ask the \(.applicationName) assistant", "Open the \(.applicationName) assistant"],
            shortTitle: "Ask the Assistant", systemImageName: "sparkles")
        AppShortcut(
            intent: WriteMailIntent(),
            phrases: ["Write a mail with \(.applicationName)", "Write with AI in \(.applicationName)"],
            shortTitle: "Write with AI", systemImageName: "square.and.pencil")
        AppShortcut(
            intent: ReplyWithAIIntent(),
            phrases: ["Reply with \(.applicationName)", "Reply with AI in \(.applicationName)", "Answer the mail with \(.applicationName)"],
            shortTitle: "Reply with AI", systemImageName: "arrowshape.turn.up.left")
    }
}
