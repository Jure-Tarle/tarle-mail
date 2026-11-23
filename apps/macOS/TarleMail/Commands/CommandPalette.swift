import SwiftUI
import TMDesign
import TMFeatures

/// The groups of the command palette, in the order of the web app (plans/01 M4.4).
enum PaletteCategory: Int, CaseIterable {
    case actions, navigation, settings, mailboxes, search

    var title: LocalizedStringKey {
        switch self {
        case .actions: "Actions"
        case .navigation: "Navigation"
        case .settings: "Settings"
        case .mailboxes: "Mailboxes"
        case .search: "Search"
        }
    }
}

struct PaletteCommand: Identifiable, Equatable {
    var id: String
    var title: String
    var category: PaletteCategory
    var symbol: String
    var shortcut: String?
    var command: MailCommand
    var isEnabled = true
    /// Extra words that find the command.
    var keywords: [String] = []

    /// Commands whose words contain every word typed, the ones that start with the text first. No text: all of them.
    static func filter(_ commands: [PaletteCommand], query: String) -> [PaletteCommand] {
        let words = query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !words.isEmpty else { return commands }
        // Titles that start with the text come first, the shorter (closer) ones before the longer.
        let matches = commands.enumerated().compactMap { index, command -> (rank: Int, length: Int, index: Int, command: PaletteCommand)? in
            let title = fold(command.title)
            let haystack = ([title] + command.keywords.map(fold)).joined(separator: " ")
            guard words.allSatisfy(haystack.contains) else { return nil }
            let starts = title.hasPrefix(words[0])
            return (starts ? 0 : 1, starts ? title.count : 0, index, command)
        }
        return matches.sorted { ($0.rank, $0.length, $0.index) < ($1.rank, $1.length, $1.index) }.map(\.command)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    /// The commands this window offers right now: actions on the selection, navigation, settings, every folder and a
    /// search for the text typed.
    @MainActor
    static func all(for model: MailWindowModel, query: String) -> [PaletteCommand] {
        var commands: [PaletteCommand] = []
        func add(
            _ id: String, _ title: String, _ category: PaletteCategory, _ symbol: String, _ command: MailCommand,
            shortcut: String? = nil, keywords: [String] = []
        ) {
            commands.append(PaletteCommand(
                id: id, title: title, category: category, symbol: symbol, shortcut: shortcut, command: command,
                isEnabled: model.isEnabled(command), keywords: keywords))
        }

        add("new", String(localized: "New Message"), .actions, "square.and.pencil", .newMessage, shortcut: "⌘N", keywords: ["compose", "write"])
        add("reply", String(localized: "Reply"), .actions, "arrowshape.turn.up.left", .reply, shortcut: "⌘R")
        add("replyAll", String(localized: "Reply All"), .actions, "arrowshape.turn.up.left.2", .replyAll, shortcut: "⇧⌘R")
        add("forward", String(localized: "Forward"), .actions, "arrowshape.turn.up.right", .forward, shortcut: "⇧⌘F")
        add("archive", String(localized: "Archive"), .actions, "archivebox", .action(.archive), shortcut: "⌃⌘A")
        add("delete", String(localized: "Delete"), .actions, "trash", .action(.delete), shortcut: "⌘⌫", keywords: ["trash", "remove"])
        add("spam", String(localized: "Mark as Spam"), .actions, "xmark.bin", .action(.markSpam), shortcut: "⇧⌘J", keywords: ["junk"])
        add("notSpam", String(localized: "Not Spam"), .actions, "tray.and.arrow.down", .action(.notSpam), keywords: ["junk"])
        if case .setFlagged(let flag) = model.flagAction() {
            add("flag", flag ? String(localized: "Flag") : String(localized: "Remove Flag"), .actions, "flag", .toggleFlag, shortcut: "⇧⌘L", keywords: ["star"])
        }
        if case .setRead(let read) = model.readAction() {
            add("read", read ? String(localized: "Mark as Read") : String(localized: "Mark as Unread"), .actions, "envelope.open", .toggleRead, shortcut: "⇧⌘U")
        }

        add("fetch", String(localized: "Get All New Mail"), .navigation, "arrow.clockwise", .fetchAll, shortcut: "⇧⌘N", keywords: ["refresh", "sync"])
        add("next", String(localized: "Next Message"), .navigation, "chevron.down", .nextMessage)
        add("previous", String(localized: "Previous Message"), .navigation, "chevron.up", .previousMessage)
        add("settings", String(localized: "Open Settings"), .settings, "gearshape", .openSettings, shortcut: "⌘,", keywords: ["preferences"])

        for entry in model.mailboxes?.favorites ?? [] {
            add("go.\(entry.id)", String(localized: "Go to \(entry.title)"), .mailboxes, "tray.2", .go(entry.selection))
        }
        for group in model.mailboxes?.groups ?? [] {
            for entry in group.roleFolders + group.customFolders {
                let title = String(localized: "Go to \(entry.title) (\(group.name))")
                add("go.\(entry.id)", title, .mailboxes, entry.role == nil ? "folder" : "tray", .go(entry.selection), keywords: [group.name])
            }
        }

        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            add("search", String(localized: "Search for “\(text)”"), .search, "magnifyingglass", .search(text), keywords: [text])
        }
        return commands
    }
}

/// ⌘K: a sheet with a filterable list of everything the window can do (plans/01 M4.4).
struct CommandPaletteView: View {
    let model: MailWindowModel
    let context: CommandContext
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: String?
    @FocusState private var isFocused: Bool

    private var commands: [PaletteCommand] {
        PaletteCommand.filter(PaletteCommand.all(for: model, query: query), query: query)
    }

    var body: some View {
        let commands = commands
        VStack(spacing: 0) {
            TextField("Type a command or a folder", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(14)
                .focused($isFocused)
                .onSubmit { run(selected.flatMap { id in commands.first { $0.id == id } } ?? commands.first) }
                .onKeyPress(.downArrow) { move(1, in: commands) }
                .onKeyPress(.upArrow) { move(-1, in: commands) }
                .accessibilityLabel("Command")
                .accessibilityIdentifier("palette.field")
            Divider()
            ScrollViewReader { proxy in
                List(selection: $selected) {
                    ForEach(PaletteCategory.allCases, id: \.self) { category in
                        let group = commands.filter { $0.category == category }
                        if !group.isEmpty {
                            Section(category.title) {
                                ForEach(group) { command in
                                    PaletteRow(command: command)
                                        .tag(command.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture { run(command) }
                                        .accessibilityAddTraits(.isButton)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .onChange(of: selected) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .accessibilityIdentifier("palette.list")
        }
        .frame(width: 520, height: 420)
        .onAppear { isFocused = true }
        .onChange(of: query) { _, _ in selected = commands.first?.id }
        .onExitCommand { dismiss() }
        .accessibilityIdentifier("palette")
    }

    private func move(_ step: Int, in commands: [PaletteCommand]) -> KeyPress.Result {
        let ordered = PaletteCategory.allCases.flatMap { category in commands.filter { $0.category == category } }
        guard !ordered.isEmpty else { return .handled }
        let current = ordered.firstIndex { $0.id == selected } ?? (step > 0 ? -1 : ordered.count)
        selected = ordered[min(max(current + step, 0), ordered.count - 1)].id
        return .handled
    }

    private func run(_ command: PaletteCommand?) {
        guard let command, command.isEnabled else { return }
        dismiss()
        // The sheet is gone before the command moves focus or opens a window.
        Task { @MainActor in model.run(command.command, in: context) }
    }
}

private struct PaletteRow: View {
    let command: PaletteCommand

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: command.symbol)
                .frame(width: 20)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityHidden(true)
            Text(verbatim: command.title)
            Spacer(minLength: 8)
            if let shortcut = command.shortcut {
                Text(verbatim: shortcut)
                    .font(.callout.monospaced())
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
        .opacity(command.isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("palette.command.\(command.id)")
    }
}
