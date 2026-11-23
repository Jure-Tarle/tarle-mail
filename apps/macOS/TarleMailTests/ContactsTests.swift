import Foundation
import Testing
import TMFeatures
import TMServerAPI
@testable import TarleMail

/// The Contacts area of the Mac app on top of the fake server (plans/01 M6.6): the workspace the table reads.
@MainActor
@Suite("Contacts")
struct ContactsTests {
    private func workspace() async throws -> (ContactsWorkspace, AccountSession) {
        let (_, session) = try await signedInApp()
        let workspace = ContactsWorkspace(session: session, debounce: .zero)
        #expect(await eventually { workspace.model.state == .loaded })
        return (workspace, session)
    }

    @Test func theTableListsTheAddressBookOfThePrimaryMailboxSortedByName() async throws {
        let (workspace, _) = try await workspace()
        #expect(workspace.model.mailboxID == "mb1")
        #expect(workspace.items.map(\.title) == ["Edsger Dijkstra", "Grace Hopper", "Linus Torvalds"])
        #expect(workspace.model.canManage)
    }

    @Test func sortingFollowsTheComparatorsOfTheHeader() async throws {
        let (workspace, _) = try await workspace()
        workspace.sortOrder = [KeyPathComparator(\ContactItem.title, comparator: .localizedStandard, order: .reverse)]
        #expect(workspace.items.map(\.title) == ["Linus Torvalds", "Grace Hopper", "Edsger Dijkstra"])

        // Manual first, then received, then sent.
        workspace.sortOrder = [KeyPathComparator(\ContactItem.sourceRank, order: .reverse)]
        #expect(workspace.items.map(\.email) == ["linus@example.test", "grace@example.test", "edsger@example.test"])

        workspace.sortOrder = [KeyPathComparator(\ContactItem.email, comparator: .localizedStandard)]
        #expect(workspace.items.first?.email == "edsger@example.test")
    }

    @Test func searchNarrowsTheListAndClearingBringsItBack() async throws {
        let (workspace, _) = try await workspace()
        workspace.updateSearch("grace")
        await workspace.waitForSearch()
        #expect(workspace.items.map(\.email) == ["grace@example.test"])
        #expect(workspace.isFiltering)

        workspace.updateSearch("nobody-like-this")
        await workspace.waitForSearch()
        #expect(workspace.model.contacts.isEmpty)
        #expect(workspace.model.state == .loaded)

        workspace.updateSearch("")
        await workspace.waitForSearch()
        #expect(workspace.items.count == 3)
        #expect(!workspace.isFiltering)
    }

    @Test func selectionOfOneRowIsTheContactTheDetailShows() async throws {
        let (workspace, _) = try await workspace()
        #expect(workspace.selectedItem == nil)
        workspace.selectedIDs = ["grace@example.test"]
        #expect(workspace.selectedItem?.title == "Grace Hopper")
        workspace.selectedIDs = ["grace@example.test", "edsger@example.test"]
        #expect(workspace.selectedItem == nil)
        #expect(workspace.selectedItems.count == 2)
    }

    @Test func createEditBlockAndDeleteGoThroughTheServer() async throws {
        let (workspace, session) = try await workspace()
        #expect(await workspace.save(address: "ken@example.test", name: "Ken Thompson", isNew: true) == nil)
        #expect(workspace.items.map(\.title).contains("Ken Thompson"))

        let ken = try #require(workspace.items.first { $0.email == "ken@example.test" })
        #expect(await workspace.save(address: ken.email, name: "Kenneth Thompson", isNew: false) == nil)
        #expect(workspace.items.contains { $0.title == "Kenneth Thompson" })

        let grace = try #require(workspace.items.first { $0.email == "grace@example.test" })
        await workspace.setBlocked(true, [grace])
        #expect(workspace.items.first { $0.email == "grace@example.test" }?.isBlocked == true)
        #expect(try await session.services.api.contacts.contact(mailboxID: "mb1", address: "grace@example.test").blocked)
        await workspace.setBlocked(false, workspace.items.filter { $0.email == "grace@example.test" })
        #expect(workspace.items.first { $0.email == "grace@example.test" }?.isBlocked == false)

        workspace.selectedIDs = [ken.id]
        await workspace.delete(workspace.items.filter { $0.email == "ken@example.test" })
        #expect(!workspace.items.contains { $0.email == "ken@example.test" })
        #expect(workspace.selectedIDs.isEmpty)
        #expect(workspace.failureMessage == nil)
    }

    @Test func aMailboxWithReadAccessOnlyShowsTheListButRefusesChanges() async throws {
        let (workspace, _) = try await workspace()
        #expect(workspace.model.mailboxes.map(\.id).contains("mb2"))
        await workspace.select(mailbox: "mb2")
        #expect(await eventually { workspace.model.state == .loaded && workspace.model.contacts.map(\.email) == ["customer@example.net"] })
        #expect(!workspace.model.canManage)
        #expect(await workspace.save(address: "x@example.test", name: "X", isNew: true) == .forbidden)

        await workspace.setBlocked(true, workspace.items)
        #expect(workspace.failureMessage != nil)
    }

    @Test func theWindowShowsTheAddressBookInPlaceOfTheMailColumnsAndLeavesItAgain() async throws {
        let (app, session) = try await signedInApp()
        #expect(session.features.contacts)
        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: .allInboxes)
        #expect(model.sidebarSelection == .mail(.allInboxes))

        model.selectSidebar(.contacts)
        #expect(model.sidebarSelection == .contacts)
        #expect(model.contacts != nil)
        #expect(model.title == String(localized: "Contacts"))
        #expect(model.openEmailID == nil)

        model.selectSidebar(.mail(.flagged))
        #expect(model.contacts == nil)
        #expect(model.sidebarSelection == .mail(.flagged))
    }

    @Test func contactsAreHiddenForAccountsWithoutTheScope() {
        let legacy = AccountFeatures(keyKind: .legacy, scopes: ["jmap"])
        #expect(!legacy.contacts)
        let withoutContacts = AccountFeatures(keyKind: .device, scopes: ["jmap", "mail:extras"])
        #expect(!withoutContacts.contacts)
        #expect(AccountFeatures(keyKind: .device, scopes: ["jmap", "contacts"]).contacts)
    }

    @Test func writingToAContactOpensAMailtoComposer() {
        let request = ComposeRequest.writing(to: "grace@example.test", accountID: "u-1")
        #expect(request.kind == .mailto)
        #expect(request.mailto == "mailto:grace@example.test")
    }
}
