import Foundation
import Testing
import TMFeatures
import TMModel
import TMStore
@testable import TarleMail

/// Message actions, search chips, the command palette and the web keys on top of the fake server (plans/01 M4).
@MainActor
@Suite("Actions, search and commands")
struct ActionAndSearchTests {
    private func window(selecting selection: MailSelection = .mailbox("mb1~inbox")) async throws -> (MailWindowModel, AccountSession) {
        let (app, session) = try await signedInApp()
        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: selection)
        let list = try #require(model.list)
        _ = await eventually { !list.rows.isEmpty }
        _ = await eventually { model.mailboxes?.groups.isEmpty == false }
        return (model, session)
    }

    // MARK: Availability decides what the menu shows

    @Test func nothingSelectedDisablesEveryActionWithAReason() async throws {
        let (model, _) = try await window()
        for action in [MailAction.archive, .delete, .markSpam, .setFlagged(true), .setRead(true)] {
            #expect(model.availability(of: action) == .disabled(.nothingSelected))
        }
        #expect(!model.isEnabled(.reply))
        #expect(!ActionPresentation.explanation(of: .nothingSelected).isEmpty)
    }

    @Test func aSelectedMessageEnablesWhatApplies() async throws {
        let (model, _) = try await window()
        model.list?.selectedIDs = ["m1"]
        #expect(model.availability(of: .archive).isEnabled)
        #expect(model.availability(of: .markSpam).isEnabled)
        #expect(model.availability(of: .notSpam) == .disabled(.alreadyDone))
        #expect(model.isEnabled(.reply))
        #expect(model.isEnabled(.replyAll))
        #expect(model.isEnabled(.forward))
        // m1 is unread and not flagged, so the menu offers "Mark as Read" and "Flag".
        #expect(model.readAction() == .setRead(true))
        #expect(model.flagAction() == .setFlagged(true))
        model.list?.selectedIDs = ["m4"]
        #expect(model.flagAction() == .setFlagged(false))
        #expect(model.readAction() == .setRead(false))
    }

    @Test func aReadOnlyMailboxDisablesTheActionsAndSaysWhy() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb2~inbox"))
        model.list?.selectedIDs = ["s1"]
        let reason = DisabledReason.noPermission(.readOnly)
        #expect(model.availability(of: .archive) == .disabled(reason))
        #expect(model.availability(of: .setFlagged(true)) == .disabled(reason))
        #expect(!model.isEnabled(.toggleFlag))
        #expect(ActionPresentation.explanation(of: reason) != ActionPresentation.explanation(of: .noPermission(.fullAccess)))
        #expect(ActionPresentation.explanation(of: reason) != ActionPresentation.explanation(of: .alreadyDone))
        #expect(model.moveTargets().allSatisfy { !model.availability(of: .move(to: SidebarRow.folderID($0))).isEnabled })
    }

    @Test func moveTargetsAreTheFoldersOfTheMailboxOfTheSelection() async throws {
        let (model, _) = try await window()
        model.list?.selectedIDs = ["m1", "m2"]
        let targets = model.moveTargets()
        #expect(targets.contains { $0.role == .archive })
        #expect(targets.contains { SidebarRow.folderID($0) == "mb1~f~projects" })
        #expect(!model.moveTargets().contains { SidebarRow.folderID($0).hasPrefix("mb2") })
        #expect(model.availability(of: .move(to: "mb1~archive")).isEnabled)
        #expect(model.availability(of: .move(to: "mb1~inbox")) == .disabled(.alreadyDone))
    }

    @Test func searchingTurnsTheListActionsOff() async throws {
        let (model, _) = try await window()
        model.list?.selectedIDs = ["m1"]
        model.search?.queryText = "invoice"
        #expect(model.isSearching)
        #expect(model.availability(of: .archive) == .disabled(.notAvailableHere))
    }

    // MARK: Acting and undoing

    @Test func archiveMovesTheMessageSelectsTheNextOneAndUndoBringsItBack() async throws {
        let (model, session) = try await window()
        let undo = UndoManager()
        model.undoManager = undo
        let list = try #require(model.list)
        undo.beginUndoGrouping()
        list.selectedIDs = ["m1"]
        model.perform(.archive)
        let archived = await eventually { !list.rows.contains { $0.id == "m1" } && undo.canUndo }
        #expect(archived)
        undo.endUndoGrouping()
        #expect(await eventually { list.selectedIDs == ["m2"] })
        #expect(try await session.services.store.email(id: "m1")?.mailboxIds == ["mb1~archive"])
        #expect(undo.undoActionName == ActionPresentation.undoName(for: .archive))

        undo.undo()
        let back = await eventually { list.rows.contains { $0.id == "m1" } }
        #expect(back)
        #expect(list.selectedIDs == ["m1"])
        #expect(try await session.services.store.email(id: "m1")?.mailboxIds == ["mb1~inbox"])
    }

    @Test func flaggingIsReversible() async throws {
        let (model, session) = try await window()
        let undo = UndoManager()
        model.undoManager = undo
        let list = try #require(model.list)
        list.selectedIDs = ["m1"]
        model.perform(model.flagAction())
        let flagged = await eventually { list.rows.first { $0.id == "m1" }?.isFlagged == true }
        #expect(flagged)
        undo.undo()
        let cleared = await eventually { list.rows.first { $0.id == "m1" }?.isFlagged == false }
        #expect(cleared)
        _ = session
    }

    @Test func deletingFromTheTrashAsksFirstAndCannotBeUndone() async throws {
        let (model, session) = try await window(selecting: .mailbox("mb1~trash"))
        // Put a message in the Trash through the outbox, then look at that folder.
        _ = try await session.services.outbox.move(emailId: "m4", from: "mb1~inbox", to: "mb1~trash")
        let list = try #require(model.list)
        let there = await eventually { list.rows.contains { $0.id == "m4" } }
        #expect(there)
        model.undoManager = UndoManager()
        list.selectedIDs = ["m4"]
        model.perform(.delete)
        #expect(model.pendingPermanentDelete == ["m4"])
        model.confirmPermanentDelete()
        let gone = await eventually { !list.rows.contains { $0.id == "m4" } }
        #expect(gone)
        #expect(model.undoManager?.canUndo == false)
    }

    // MARK: Folders

    @Test func foldersCanOnlyBeManagedWithFullAccess() async throws {
        let (model, _) = try await window()
        let mailboxes = try #require(model.mailboxes)
        #expect(mailboxes.canManageFolders(in: "mb1"))
        #expect(mailboxes.canManageFolders(in: "mb5"))
        #expect(!mailboxes.canManageFolders(in: "mb2"))
        #expect(model.canCreateFolder)
        model.beginNewFolder()
        #expect(model.folderPrompt == .create(mailboxID: "mb1", parent: nil))
    }

    // MARK: Search

    @Test func searchTokensBecomeChips() {
        let query = SearchQuery.parse(#"from:grace "big plan" -draft has:attachment is:unread -is:starred newer:7d"#)
        let chips = SearchChips.chips(for: query)
        #expect(chips.map(\.kind).filter { $0 == .term }.count == 3)
        #expect(chips.first { $0.id == "term0" }?.title.contains("grace") == true)
        #expect(chips.first { $0.id == "term0" }?.systemImage == "person")
        #expect(chips.first { $0.id == "term1" }?.title == "“big plan”")
        #expect(chips.first { $0.id == "term2" }?.isExcluded == true)
        #expect(chips.first { $0.id == "attachment" }?.kind == .flag)
        #expect(chips.first { $0.id == "attachment" }?.isExcluded == false)
        #expect(chips.first { $0.id == "unread" }?.systemImage == "circle.fill")
        #expect(chips.first { $0.id == "starred" }?.isExcluded == true)
        #expect(chips.first { $0.id == "newer" }?.kind == .date)
        #expect(SearchChips.chips(for: SearchQuery.parse("-has:attachment is:read")).map(\.isExcluded) == [true, false])
        #expect(SearchChips.chips(for: SearchQuery.parse("")).isEmpty)
    }

    @Test func theSearchFieldFindsMessagesAndTheScopeFollowsTheOpenFolder() async throws {
        let (model, _) = try await window()
        let search = try #require(model.search)
        search.queryText = "invoice"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["m3"])
        #expect(model.currentSearchScope == .allMailboxes)
        model.searchScope = .currentMailbox
        #expect(model.currentSearchScope == .mailbox("mb1~inbox"))
        #expect(search.scope == .mailbox("mb1~inbox"))
        model.searchSelection = "m3"
        #expect(model.openEmailID == "m3")
        #expect(model.composeRequest(.reply)?.emailID == "m3")
    }

    // MARK: Commands

    @Test func theKeyboardReachesEveryMainAction() async throws {
        let (model, _) = try await window()
        model.list?.selectedIDs = ["m1"]
        var composed: [ComposeRequest] = []
        let context = CommandContext(openCompose: { composed.append($0) }, openSettings: {})
        model.run(.newMessage, in: context)
        model.run(.reply, in: context)
        model.run(.replyAll, in: context)
        model.run(.forward, in: context)
        #expect(composed.map(\.kind) == [.new, .reply, .replyAll, .forward])
        #expect(composed.dropFirst().allSatisfy { $0.emailID == "m1" })
        model.run(.nextMessage, in: context)
        #expect(model.list?.selectedIDs == ["m2"])
        model.run(.previousMessage, in: context)
        #expect(model.list?.selectedIDs == ["m1"])
        model.run(.go(.flagged), in: context)
        #expect(model.selection == .flagged)
    }

    @Test func theWebKeysMapToCommandsAndGStartsASequence() {
        #expect(WebShortcuts.resolve("e", pending: false) == .init(command: .action(.archive), pending: false))
        #expect(WebShortcuts.resolve("#", pending: false).command == .action(.delete))
        #expect(WebShortcuts.resolve("c", pending: false).command == .newMessage)
        #expect(WebShortcuts.resolve("g", pending: false) == .init(command: nil, pending: true))
        #expect(WebShortcuts.resolve("i", pending: true).command == .go(.allInboxes))
        #expect(WebShortcuts.resolve("x", pending: true) == .init(command: nil, pending: false))
        #expect(WebShortcuts.resolve("z", pending: false) == .init(command: nil, pending: false))
    }

    @Test func thePaletteListsCommandsAndFoldersAndFiltersByWords() async throws {
        let (model, _) = try await window()
        model.list?.selectedIDs = ["m1"]
        let all = PaletteCommand.all(for: model, query: "")
        #expect(PaletteCategory.allCases.filter { category in all.contains { $0.category == category } }
            == [.actions, .navigation, .settings, .mailboxes])
        #expect(all.first { $0.id == "archive" }?.isEnabled == true)
        #expect(all.first { $0.id == "notSpam" }?.isEnabled == false)
        #expect(all.contains { $0.id == "go.mb1~f~projects" })

        let projects = PaletteCommand.filter(PaletteCommand.all(for: model, query: "projects"), query: "projects")
        #expect(projects.contains { $0.id == "go.mb1~f~projects" })
        #expect(projects.contains { $0.id == "search" && $0.category == .search })
        #expect(projects.first { $0.category == .search }?.command == .search("projects"))
        // Words in any order, without regard to case or accents.
        let fixtures = [
            PaletteCommand(id: "a", title: "Reply All", category: .actions, symbol: "", command: .replyAll),
            PaletteCommand(id: "b", title: "Reply", category: .actions, symbol: "", command: .reply),
            PaletteCommand(id: "c", title: "Go to Überblick", category: .mailboxes, symbol: "", command: .fetchAll, keywords: ["Overview"]),
        ]
        #expect(PaletteCommand.filter(fixtures, query: "ALL reply").map(\.id) == ["a"])
        #expect(PaletteCommand.filter(fixtures, query: "reply").map(\.id) == ["b", "a"])
        #expect(PaletteCommand.filter(fixtures, query: "uberblick").map(\.id) == ["c"])
        #expect(PaletteCommand.filter(fixtures, query: "overview go").map(\.id) == ["c"])
        #expect(PaletteCommand.filter(fixtures, query: "").count == 3)
        #expect(PaletteCommand.filter(all, query: "zzzz").isEmpty)
    }

    @Test func theOutboxNamesWhatItIsDoing() {
        let draft = Draft(subject: "Plan", messageId: "x", updatedAt: .now)
        let send = OutboxEntry(item: OutboxItem(payload: .send(draft, sendAfter: .now), createdAt: .now))
        #expect(OutboxModel.describe(send).contains("Plan"))
        let move = OutboxEntry(item: OutboxItem(payload: .move(emailId: "m1", from: "a", to: "b"), createdAt: .now))
        #expect(OutboxModel.describe(move) != OutboxModel.describe(send))
    }
}
