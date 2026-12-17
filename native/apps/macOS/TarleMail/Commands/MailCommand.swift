import Foundation
import TMFeatures
import TMModel

/// Everything a keyboard shortcut, the command palette or a web-style single key can do in a mail window
/// (plans/01 M4.4). One place runs them, so the menu, the palette and the keys cannot drift apart.
enum MailCommand: Hashable {
    case newMessage, reply, replyAll, forward
    case action(MailAction)
    case toggleRead, toggleFlag
    case nextMessage, previousMessage
    /// Starts a search with this text; empty only puts the cursor in the search field.
    case search(String)
    case go(MailSelection)
    case fetchAll
    case openSettings
    /// Shows or hides the notes of the open conversation (plans/01 M6.4).
    case toggleNotes
    /// Shows or hides the assistant column.
    case toggleAssistant
    /// The active message in a window of its own (plans/01 M1).
    case openInWindow
    /// The raw source of the active message, in a sheet.
    case viewOriginal
    /// The files of the active message into a folder the user picks.
    case saveAttachments
}

/// What a command needs from the scene: opening windows is an environment action of the views.
struct CommandContext {
    var openCompose: (ComposeRequest) -> Void
    var openSettings: () -> Void
    var openMessage: (MessageWindowRequest) -> Void = { _ in }
    /// Asks the user for a folder; nil when they cancel.
    var chooseFolder: @MainActor () -> URL? = { nil }
}

extension MailWindowModel {
    func isEnabled(_ command: MailCommand) -> Bool {
        switch command {
        case .newMessage: session != nil
        case .reply, .replyAll, .forward: openEmailID != nil
        case .action(let action): availability(of: action).isEnabled
        case .toggleRead: availability(of: readAction()).isEnabled
        case .toggleFlag: availability(of: flagAction()).isEnabled
        case .nextMessage, .previousMessage: list?.rows.isEmpty == false && !isSearching && showsMail
        case .search, .openSettings: true
        case .toggleNotes: session?.features.extras == true && openEmailID != nil
        case .toggleAssistant: session?.features.agent == true
        case .openInWindow, .viewOriginal: activeEmailID != nil && showsMail
        case .saveAttachments: !activeAttachments.isEmpty
        case .go, .fetchAll: session != nil
        }
    }

    func run(_ command: MailCommand, in context: CommandContext) {
        guard isEnabled(command) else { return }
        switch command {
        case .newMessage:
            composeRequest(.new).map(context.openCompose)
        case .reply:
            composeRequest(.reply).map(context.openCompose)
        case .replyAll:
            composeRequest(.replyAll).map(context.openCompose)
        case .forward:
            composeRequest(.forward).map(context.openCompose)
        case .action(let action):
            perform(action)
        case .toggleRead:
            perform(readAction())
        case .toggleFlag:
            perform(flagAction())
        case .nextMessage:
            step(by: 1)
        case .previousMessage:
            step(by: -1)
        case .search(let text):
            beginSearch(text)
        case .go(let selection):
            select(selection)
            focusRequest = .list
        case .fetchAll:
            fetchAll()
        case .openSettings:
            context.openSettings()
        case .toggleNotes:
            isNotesShown.toggle()
        case .toggleAssistant:
            isAssistantShown.toggle()
        case .openInWindow:
            messageWindowRequest.map(context.openMessage)
        case .viewOriginal:
            showOriginal()
        case .saveAttachments:
            guard let directory = context.chooseFolder() else { return }
            Task { await saveAttachments(to: directory) }
        }
    }

    /// Moves the selection of the list to the next or previous message.
    private func step(by offset: Int) {
        guard let list, !list.rows.isEmpty else { return }
        let current = list.rows.lastIndex { list.selectedIDs.contains($0.id) }
        let target = min(max((current ?? (offset > 0 ? -1 : list.rows.count)) + offset, 0), list.rows.count - 1)
        list.selectedIDs = [list.rows[target].id]
    }
}

/// The single keys of the web app, for those who want them (Settings › Keyboard). `g` starts a two-key sequence.
enum WebShortcuts {
    struct Outcome: Equatable {
        var command: MailCommand?
        /// `g` was pressed: the next key picks the folder.
        var pending: Bool
    }

    static let defaultsKey = "keyboard.webShortcuts"

    /// Lines of the reference in Settings.
    static let reference: [(keys: String, title: String)] = [
        ("c", String(localized: "New message")),
        ("r", String(localized: "Reply")),
        ("a", String(localized: "Reply all")),
        ("f", String(localized: "Forward")),
        ("e", String(localized: "Archive")),
        ("#", String(localized: "Delete")),
        ("!", String(localized: "Mark as spam")),
        ("s", String(localized: "Flag or remove flag")),
        ("j / k", String(localized: "Next or previous message")),
        ("/", String(localized: "Search")),
        ("g i", String(localized: "Go to All Inboxes")),
        ("g s", String(localized: "Go to Flagged")),
        ("g d", String(localized: "Go to Drafts")),
        ("g t", String(localized: "Go to Sent")),
    ]

    static func resolve(_ key: String, pending: Bool) -> Outcome {
        if pending {
            let target: MailSelection? = switch key {
            case "i": .allInboxes
            case "s": .flagged
            case "d": .drafts
            case "t": .sent
            default: nil
            }
            return Outcome(command: target.map(MailCommand.go), pending: false)
        }
        let command: MailCommand? = switch key {
        case "c": .newMessage
        case "r": .reply
        case "a": .replyAll
        case "f": .forward
        case "e": .action(.archive)
        case "#": .action(.delete)
        case "!": .action(.markSpam)
        case "s": .toggleFlag
        case "j": .nextMessage
        case "k": .previousMessage
        case "/": .search("")
        default: nil
        }
        return Outcome(command: command, pending: key == "g")
    }
}
