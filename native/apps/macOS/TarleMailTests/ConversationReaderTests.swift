import Foundation
import Testing
import TMFeatures
import TMModel
@testable import TarleMail

/// Conversations, View Original, Save Attachments, the message window and the View menu on the fake server (plans/01
/// M1, M3.2, M3.3).
@MainActor
// Serialized: `theExpandAllPreferenceOpensEveryMessage` sets a user default that every conversation of the suite reads.
@Suite("Conversation reader and message commands", .serialized)
struct ConversationReaderTests {
    private func window(selecting selection: MailSelection = .mailbox("mb1~inbox")) async throws -> (MailWindowModel, AccountSession) {
        let (app, session) = try await signedInApp()
        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: selection)
        let list = try #require(model.list)
        _ = await eventually { !list.rows.isEmpty }
        return (model, session)
    }

    /// Selects `id` and opens it like the reader column does: the reader, the conversation, then the next row.
    private func open(_ id: String, in model: MailWindowModel) async {
        model.list?.selectedIDs = [id]
        await model.reader?.open(emailId: id)
        await model.conversation?.open(emailId: id)
    }

    // MARK: Conversation mode

    @Test func conversationsGroupTheListWithTheCountOfTheThread() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb1~archive"))
        let list = try #require(model.list)
        #expect(list.rows.map(\.id) == ["c3", "c2", "c1"])
        model.showsConversations = true
        #expect(await eventually { list.rows.map(\.id) == ["c3"] })
        #expect(await eventually { list.rows.first?.threadCount == 3 })
        model.showsConversations = false
        #expect(await eventually { list.rows.count == 3 })
    }

    @Test func aNewWindowStartsWithTheCurrentConversationSetting() async throws {
        let (app, session) = try await signedInApp()
        let model = MailWindowModel(environment: app.environment)
        model.showsConversations = true
        model.attach(to: session, restoring: .mailbox("mb1~archive"))
        let list = try #require(model.list)
        #expect(list.groupsConversations)
        #expect(await eventually { list.rows.map(\.id) == ["c3"] })
    }

    @Test func theReaderShowsTheWholeThreadWithOnlyTheNewestExpanded() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb1~archive"))
        await open("c3", in: model)
        let conversation = try #require(model.conversation)
        #expect(conversation.messages.map(\.id) == ["c1", "c2", "c3"])
        #expect(conversation.expandedIDs == ["c3"])
        #expect(model.activeEmailID == "c3")

        await conversation.toggle("c1")
        #expect(conversation.isExpanded("c1"))
        // Reply addresses the message last touched.
        #expect(model.activeEmailID == "c1")
        #expect(model.composeRequest(.reply)?.emailID == "c1")
        conversation.collapseAll()
        #expect(conversation.expandedIDs.isEmpty)
        await conversation.expandAll()
        #expect(conversation.isFullyExpanded)
    }

    @Test func theExpandAllPreferenceOpensEveryMessage() async throws {
        let before = UserDefaults.standard.object(forKey: LocalPreference.expandsAllKey)
        defer { UserDefaults.standard.set(before, forKey: LocalPreference.expandsAllKey) }
        UserDefaults.standard.set(true, forKey: LocalPreference.expandsAllKey)
        let (model, _) = try await window(selecting: .mailbox("mb1~archive"))
        await open("c3", in: model)
        #expect(model.conversation?.isFullyExpanded == true)
        #expect(model.conversation?.reader(for: "c1").state == .loaded)
    }

    @Test func aMessageWithoutAThreadIsNoConversation() async throws {
        let (model, _) = try await window()
        await open("m1", in: model)
        #expect(model.conversation?.isConversation == false)
        #expect(model.activeEmailID == "m1")
    }

    // MARK: Menu states

    @Test func theMessageCommandsNeedAMessage() async throws {
        let (model, _) = try await window()
        for command in [MailCommand.viewOriginal, .openInWindow, .saveAttachments] {
            #expect(!model.isEnabled(command))
        }
        await open("m1", in: model)
        #expect(model.isEnabled(.viewOriginal))
        #expect(model.isEnabled(.openInWindow))
        // m1 has no files.
        #expect(!model.isEnabled(.saveAttachments))
        await open("m3", in: model)
        #expect(model.isEnabled(.saveAttachments))
    }

    @Test func openInANewWindowAsksForTheActiveMessageOfTheAccount() async throws {
        let (model, session) = try await window(selecting: .mailbox("mb1~archive"))
        await open("c3", in: model)
        await model.conversation?.toggle("c1")
        var opened: [MessageWindowRequest] = []
        model.run(.openInWindow, in: CommandContext(openCompose: { _ in }, openSettings: {}, openMessage: { opened.append($0) }))
        #expect(opened == [MessageWindowRequest(accountID: session.id.rawValue, emailID: "c1")])
    }

    @Test func aMessageWindowAlwaysShowsItsMessage() async throws {
        let (app, session) = try await signedInApp()
        let model = MailWindowModel(environment: app.environment)
        model.attachMessage("c3", to: session)
        #expect(model.openEmailID == "c3" && model.activeEmailID == "c3")
        #expect(model.isEnabled(.reply) && model.isEnabled(.viewOriginal))
        await model.reader?.open(emailId: "c3")
        await model.conversation?.open(emailId: "c3")
        #expect(model.conversation?.messages.count == 3)
        #expect(model.composeRequest(.forward)?.emailID == "c3")
        let request = MessageWindowRequest(accountID: session.id.rawValue, emailID: "c3")
        let restored = try JSONDecoder().decode(MessageWindowRequest.self, from: JSONEncoder().encode(request))
        #expect(restored == request)
    }

    @Test func aMessageWindowLosesItsAccountWhenItSignsOut() async throws {
        let (app, session) = try await signedInApp()
        let request = MessageWindowRequest(accountID: session.id.rawValue, emailID: "c3")
        #expect(MessageWindow.session(for: request, in: app.environment) === session)
        // The window reads the sessions of the observable environment, so this change reaches its body.
        _ = try await app.environment.signOut(session.id)
        #expect(MessageWindow.session(for: request, in: app.environment) == nil)
    }

    @Test func thePreviewLinesMenuUsesTheSettingOfTheList() {
        #expect(ListPreference.previewLineChoices == [0, 1, 2, 3])
        #expect(LocalPreference.previewLinesKey == "list.previewLines")
        #expect(ListPreference.showsConversationsKey == "list.showConversations")
    }

    // MARK: View Original

    @Test func viewOriginalShowsTheRawSourceAsText() async throws {
        let (model, _) = try await window()
        await open("m3", in: model)
        model.showOriginal()
        #expect(model.original?.state == .loading)
        #expect(await eventually {
            if case .loaded = model.original?.state { true } else { false }
        })
        guard case .loaded(let source)? = model.original?.state else {
            Issue.record("the source did not load")
            return
        }
        #expect(source.text.contains("Subject: Invoice 2026-11"))
        // The tags in the body stay what they are: characters.
        #expect(source.text.contains("<b>Not rendered</b>"))
        #expect(!source.isTruncated)
        model.closeOriginal()
        #expect(model.original == nil)
    }

    @Test func savingTheOriginalWritesTheWholeMessage() async throws {
        let (model, _) = try await window()
        await open("m3", in: model)
        model.showOriginal()
        #expect(await eventually {
            if case .loaded = model.original?.state { true } else { false }
        })
        let file = FileManager.default.temporaryDirectory.appending(path: "original-\(UUID().uuidString).eml")
        defer { try? FileManager.default.removeItem(at: file) }
        await model.saveOriginal(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Message-ID: <m3@"))
    }

    // MARK: Save Attachments

    @Test func saveAttachmentsWritesTheFilesAndKeepsWhatIsThere() async throws {
        let (model, _) = try await window()
        await open("m3", in: model)
        let folder = FileManager.default.temporaryDirectory.appending(path: "attachments-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = await model.saveAttachments(to: folder)
        #expect(first.failed.isEmpty)
        #expect(first.saved.map(\.lastPathComponent) == ["invoice-2026-11.pdf"])
        #expect(try String(contentsOf: folder.appending(path: "invoice-2026-11.pdf"), encoding: .utf8) == "attachment:att~inv1")
        #expect(model.notice?.isError == false)

        // A second save does not replace the first file.
        let second = await model.saveAttachments(to: folder)
        #expect(second.saved.map(\.lastPathComponent) == ["invoice-2026-11 2.pdf"])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["invoice-2026-11 2.pdf", "invoice-2026-11.pdf"])
    }

    @Test func theCommandAsksForAFolderAndCancellingSavesNothing() async throws {
        let (model, _) = try await window()
        await open("m3", in: model)
        var asked = 0
        model.run(.saveAttachments, in: CommandContext(openCompose: { _ in }, openSettings: {}, chooseFolder: { asked += 1; return nil }))
        #expect(asked == 1)
        #expect(model.notice == nil)

        let folder = FileManager.default.temporaryDirectory.appending(path: "attachments-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        model.run(.saveAttachments, in: CommandContext(openCompose: { _ in }, openSettings: {}, chooseFolder: { folder }))
        #expect(await eventually { (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count == 1 })
    }

    @Test func attachmentNamesNeverEscapeTheFolder() {
        let folder = URL(filePath: "/tmp/target", directoryHint: .isDirectory)
        let attachment = Attachment(blobId: BlobRef(kind: .attachment, id: "x"), name: "../../etc/passwd", type: "text/plain", size: 1)
        let name = AttachmentLoader.fileName(of: attachment)
        #expect(AttachmentLoader.freeFile(for: name, in: folder).deletingLastPathComponent().path == "/tmp/target")
    }

    // MARK: Preloading

    @Test func openingAMessagePreloadsTheBodyOfTheNextRow() async throws {
        let (model, session) = try await window()
        let rows = try #require(model.list?.rows.map(\.id))
        #expect(rows.prefix(2) == ["m1", "m2"])
        #expect(try await session.services.store.body(emailId: "m2") == nil)
        await open("m1", in: model)
        #expect(model.nextRowID(after: "m1") == "m2")
        await model.prefetchNext(after: "m1")
        #expect(try await session.services.store.body(emailId: "m2") != nil)
        #expect(model.nextRowID(after: rows.last ?? "") == nil)
    }
}
