import Foundation
import Observation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct DriveBrowserModelTests {
    private let list = "\(driveBase)/items"
    private let bulk = "\(driveBase)/items/bulk"

    private func make(
        view: DriveView = .my, folder: String? = nil, items: [String] = [], role: String = "owner", driveEnabled: Bool = true
    ) async throws -> (model: DriveBrowserModel, http: FakeHTTP) {
        let (session, _, http) = try await driveSession(driveEnabled: driveEnabled)
        http.json("GET", list, listingJSON(items, role: role))
        let model = DriveBrowserModel(session: session, view: view, folderID: folder, sleep: { _ in })
        return (model, http)
    }

    private let sample = [
        entryJSON("f1", "Zeta.pdf", size: 300, owner: "Bob", updated: "2026-11-01T10:00:00Z"),
        entryJSON("f2", "alpha.txt", size: 10, owner: "Carl", updated: "2026-11-03T10:00:00Z"),
        entryJSON("d1", "Taxes", kind: "folder", size: 0, owner: "Anna", updated: "2026-10-01T10:00:00Z"),
    ]

    // MARK: States

    @Test func loadsListingStorageAndPath() async throws {
        let (model, http) = try await make(folder: "d1", items: sample)
        http.json(
            "GET", list,
            listingJSON(sample, path: #"[{"id":"d1","name":"Taxes"}]"#, used: 2500, limit: "10000"))
        await model.reload()
        #expect(model.state == .loaded)
        #expect(model.rows.count == 3)
        #expect(model.path.map(\.id) == ["d1"] && model.path.map(\.name) == ["Taxes"])
        #expect(model.storageUsed == 2500 && model.storageLimit == 10_000 && model.storageFraction == 0.25)
        let query = queryItems(try #require(http.requests("GET", list).last))
        #expect(query["view"] == "my" && query["parent"] == "d1" && query["q"] == nil && query["types"] == nil)
    }

    @Test func aLoadThatChangesOnlyTheItemsIsObservable() async throws {
        let (model, http) = try await make(items: sample)
        await model.reload()
        #expect(model.state == .loaded)
        let revision = model.revision
        let changed = Counter()
        withObservationTracking({ _ = model.rows }, onChange: { changed.increment() })
        http.json("GET", list, listingJSON(sample + [entryJSON("f3", "new.txt", size: 1, owner: "Bob", updated: "2026-11-04T10:00:00Z")]))
        await model.reload()
        #expect(model.state == .loaded && model.rows.count == 4)
        #expect(changed.value == 1)
        #expect(model.revision == revision + 1)
    }

    @Test func changesYieldAfterEveryLoad() async throws {
        let (model, http) = try await make(items: sample)
        var iterator = model.changes().makeAsyncIterator()
        await model.reload()
        #expect(await iterator.next() != nil)
        http.json("GET", list, listingJSON([]))
        await model.reload()
        #expect(await iterator.next() != nil)
        #expect(model.state == .empty)
    }

    @Test func noQuotaMeansNoFraction() async throws {
        let (model, http) = try await make()
        http.json("GET", list, listingJSON([], limit: "null"))
        await model.reload()
        #expect(model.storageLimit == nil && model.storageFraction == nil)
    }

    @Test func emptyPlaceIsEmpty() async throws {
        let (model, _) = try await make()
        await model.reload()
        #expect(model.state == .empty && model.rows.isEmpty && !model.isFiltering)
    }

    @Test func driveSwitchedOffIsItsOwnState() async throws {
        let (model, http) = try await make(driveEnabled: false)
        await model.reload()
        #expect(model.state == .driveDisabled)
        #expect(http.requests("GET", list).isEmpty)
    }

    @Test func profileThatHasNotArrivedIsFetchedBeforeJudging() async throws {
        let (session, _, http) = try await driveSession(refresh: false)
        http.json("GET", list, listingJSON([]))
        let model = DriveBrowserModel(session: session, sleep: { _ in })
        #expect(!session.features.drive)
        await model.reload()
        #expect(model.state == .empty)
    }

    @Test func legacyKeyHasNoDrive() async throws {
        let f = try await Fixture.make(keyKind: .legacy, scopes: ["jmap"])
        let model = DriveBrowserModel(session: f.session, sleep: { _ in })
        await model.reload()
        #expect(model.state == .driveDisabled)
        #expect(f.http.requests("GET", list).isEmpty)
    }

    @Test func offlineKeepsWhatWasLoaded() async throws {
        let (model, http) = try await make(items: sample)
        await model.reload()
        http.fail("GET", list, .transport(.notConnectedToInternet))
        await model.reload()
        #expect(model.state == .offline)
        #expect(model.rows.count == 3)
    }

    @Test func serverForbiddenIsItsOwnState() async throws {
        let (model, http) = try await make()
        http.fail("GET", list, .forbidden(body: Data()))
        await model.reload()
        #expect(model.state == .forbidden)
    }

    @Test func otherFailuresAreFailed() async throws {
        let (model, http) = try await make()
        http.fail("GET", list, .server(status: 500, body: Data()))
        await model.reload()
        guard case .failed = model.state else {
            Issue.record("expected failed, got \(model.state)")
            return
        }
    }

    // MARK: Sorting, search, filter

    @Test func foldersComeFirstThenTheSortKey() async throws {
        let (model, _) = try await make(items: sample)
        await model.reload()
        #expect(model.rows.map(\.id) == ["d1", "f2", "f1"])
        model.sortAscending = false
        #expect(model.rows.map(\.id) == ["d1", "f1", "f2"])
        model.sortKey = .size
        model.sortAscending = true
        #expect(model.rows.map(\.id) == ["d1", "f2", "f1"])
        model.sortKey = .date
        #expect(model.rows.map(\.id) == ["d1", "f1", "f2"])
        model.sortKey = .owner
        #expect(model.rows.map(\.id) == ["d1", "f1", "f2"])
        model.sortAscending = false
        #expect(model.rows.map(\.id) == ["d1", "f2", "f1"])
    }

    @Test func searchAndTypeFilterGoToTheServer() async throws {
        let (model, http) = try await make(items: sample)
        await model.reload()
        await model.updateSearch("  tax ")
        await model.setTypeFilter(.photos)
        let query = queryItems(try #require(http.requests("GET", list).last))
        #expect(query["q"] == "tax" && query["types"] == "photos")
        #expect(model.isFiltering)
        await model.updateSearch("")
        await model.setTypeFilter(.all)
        let cleared = queryItems(try #require(http.requests("GET", list).last))
        #expect(cleared["q"] == nil && cleared["types"] == nil && !model.isFiltering)
    }

    @Test func aNewerSearchSupersedesTheDebouncedOne() async throws {
        let (session, _, http) = try await driveSession()
        http.json("GET", list, listingJSON([]))
        let gate = Gate()
        let sleeps = Counter()
        // The first pause hangs until the second search has run; the later ones return at once.
        let model = DriveBrowserModel(session: session, sleep: { _ in
            sleeps.increment()
            if sleeps.value == 1 { await gate.wait() }
        })
        async let first: Void = model.updateSearch("a")
        while !(await gate.isWaiting) { await Task.yield() }
        await model.updateSearch("ab")
        await gate.open()
        await first
        let queries = http.requests("GET", list).map { queryItems($0)["q"] }
        // Only the newest text was searched, once.
        #expect(queries == ["ab"])
    }

    // MARK: Permissions

    @Test func rolesGateTheActions() async throws {
        let (model, http) = try await make(items: [
            entryJSON("own", "Mine.txt", role: "owner"), entryJSON("ed", "Edit.txt", role: "edit"),
            entryJSON("vw", "View.txt", role: "view"),
        ])
        await model.reload()
        func allowed(_ id: String) -> [DriveAction] {
            let row = model.rows.first { $0.id == id }!
            return [.rename, .move, .trash, .restore, .deletePermanently, .share, .download].filter(row.allows)
        }
        #expect(allowed("own") == [.rename, .move, .trash, .share, .download])
        #expect(allowed("ed") == [.rename, .trash, .download])
        #expect(allowed("vw") == [.download])

        let before = http.requests("PATCH", "\(driveBase)/items/vw").count
        #expect(await model.rename(id: "vw", to: "New") == false)
        #expect(model.lastError?.reason == .notAllowed)
        #expect(http.requests("PATCH", "\(driveBase)/items/vw").count == before)
        #expect(!model.canPerform(.trash, on: ["own", "vw"]))
        #expect(model.canPerform(.trash, on: ["own", "ed"]))
        #expect(await model.move(ids: ["ed"], to: nil) == false)
    }

    @Test func trashedItemsOnlyOfferRestoreAndDeleteToTheOwner() async throws {
        let (model, _) = try await make(
            view: .trash,
            items: [entryJSON("a", "a.txt", trashed: true), entryJSON("b", "b.txt", role: "edit", trashed: true)])
        await model.reload()
        let a = try #require(model.rows.first { $0.id == "a" })
        let b = try #require(model.rows.first { $0.id == "b" })
        #expect([.rename, .trash, .share, .download].allSatisfy { !a.allows($0) })
        #expect(a.allows(.restore) && a.allows(.deletePermanently))
        #expect(!b.allows(.restore) && !b.allows(.deletePermanently))
    }

    @Test func attachmentsFollowTheirCanDeleteFlag() async throws {
        let (model, _) = try await make(
            view: .attachments,
            items: [
                entryJSON("at1", "scan.png", role: "view", attachment: true),
                entryJSON("at2", "locked.png", role: "view", attachment: true, canDelete: false),
            ])
        await model.reload()
        let one = try #require(model.rows.first { $0.id == "at1" })
        let two = try #require(model.rows.first { $0.id == "at2" })
        #expect(one.allows(.trash) && one.allows(.download) && !one.allows(.rename) && !one.allows(.share))
        #expect(!two.allows(.trash) && two.allows(.download))
    }

    @Test func addingItemsNeedsEditRightsInAMyFilesOrSharedFolder() async throws {
        let (mine, _) = try await make()
        #expect(!mine.canAddItems)
        await mine.reload()
        #expect(mine.canAddItems)
        let (sharedRoot, _) = try await make(view: .shared, role: "view")
        await sharedRoot.reload()
        #expect(!sharedRoot.canAddItems)
        let (sharedFolder, _) = try await make(view: .shared, folder: "d1", role: "edit")
        await sharedFolder.reload()
        #expect(sharedFolder.canAddItems)
        let (trash, _) = try await make(view: .trash)
        await trash.reload()
        #expect(!trash.canAddItems)
    }

    // MARK: Actions

    @Test func renameSendsThePatchAndReloads() async throws {
        let (model, http) = try await make(items: sample)
        http.json("PATCH", "\(driveBase)/items/f1", #"{"item":\#(entryJSON("f1", "Neu.pdf"))}"#)
        await model.reload()
        let loads = http.requests("GET", list).count
        #expect(await model.rename(id: "f1", to: " Neu.pdf "))
        #expect(try jsonBody(try #require(http.requests("PATCH", "\(driveBase)/items/f1").last))["name"] as? String == "Neu.pdf")
        #expect(http.requests("GET", list).count == loads + 1)
        #expect(await model.rename(id: "f1", to: "   ") == false)
        #expect(model.lastError?.reason == .invalidName)
    }

    @Test func createFolderGoesIntoTheCurrentFolder() async throws {
        let (model, http) = try await make(folder: "d1", items: sample)
        http.json("POST", list, #"{"item":\#(entryJSON("n1", "New", kind: "folder"))}"#)
        await model.reload()
        #expect(await model.createFolder(named: "New"))
        let body = try jsonBody(try #require(http.requests("POST", list).last))
        #expect(body["name"] as? String == "New" && body["parentId"] as? String == "d1")
    }

    @Test func moveUsesTheBulkRouteAndRefusesAFolderIntoItself() async throws {
        let (model, http) = try await make(items: sample)
        http.json("POST", bulk, #"{"count":1}"#)
        await model.reload()
        #expect(await model.move(ids: ["d1"], to: "d1") == false)
        #expect(model.lastError?.reason == .cannotMoveIntoItself)
        #expect(http.requests("POST", bulk).isEmpty)
        #expect(await model.move(ids: ["f1"], to: "d1"))
        let body = try jsonBody(try #require(http.requests("POST", bulk).last))
        #expect(body["action"] as? String == "move" && body["parentId"] as? String == "d1")
        #expect(body["ids"] as? [String] == ["f1"])
    }

    @Test func moveTargetsLeaveOutTheItemsAndWhatIsInsideThem() async throws {
        let (model, http) = try await make(items: sample)
        http.json(
            "GET", "\(driveBase)/folders",
            #"{"folders":[{"id":"a","name":"A","parentId":null},{"id":"b","name":"B","parentId":"a"},{"id":"c","name":"C","parentId":"b"},{"id":"z","name":"Z","parentId":null}]}"#)
        let targets = try #require(await model.moveTargets(for: ["a"]))
        #expect(targets.map(\.id) == ["z"])
    }

    @Test func trashAndRestoreUseTheBulkRoute() async throws {
        let (model, http) = try await make(items: sample)
        http.json("POST", bulk, #"{"count":2}"#)
        await model.reload()
        model.selectedIDs = ["f1", "f2"]
        #expect(await model.trash(ids: model.selectedIDs))
        let body = try jsonBody(try #require(http.requests("POST", bulk).last))
        #expect(body["action"] as? String == "trash" && Set(body["ids"] as? [String] ?? []) == ["f1", "f2"])
    }

    @Test func bulkIsSplitInto200Ids() async throws {
        let many = (0..<250).map { entryJSON("i\($0)", "n\($0)") }
        let (model, http) = try await make(items: many)
        http.on("POST", bulk) { request in
            let ids = (try? jsonBody(request)["ids"] as? [String]) ?? []
            return HTTPResponse(status: 200, body: Data(#"{"count":\#(ids.count)}"#.utf8))
        }
        await model.reload()
        #expect(await model.trash(ids: Set(model.rows.map(\.id))))
        let sizes = http.requests("POST", bulk).map { ((try? jsonBody($0)["ids"] as? [String]) ?? []).count }
        #expect(sizes == [200, 50])
    }

    @Test func nothingChangedIsReported() async throws {
        let (model, http) = try await make(items: sample)
        http.json("POST", bulk, #"{"count":0}"#)
        await model.reload()
        #expect(await model.trash(ids: ["f1"]) == false)
        #expect(model.lastError?.reason == .nothingChanged)
    }

    @Test func permanentDeleteNeedsConfirmationAndTheOwner() async throws {
        let (model, http) = try await make(view: .trash, items: [entryJSON("a", "a.txt", trashed: true)])
        http.json("POST", bulk, #"{"count":1}"#)
        await model.reload()
        #expect(await model.deletePermanently(ids: ["a"], confirmed: false) == false)
        #expect(model.lastError?.reason == .confirmationRequired)
        #expect(http.requests("POST", bulk).isEmpty)
        #expect(await model.deletePermanently(ids: ["a"], confirmed: true))
        #expect(try jsonBody(try #require(http.requests("POST", bulk).last))["action"] as? String == "delete")
        #expect(await model.restore(ids: ["missing"]) == false)
        #expect(model.lastError?.reason == .notAllowed)
    }

    @Test func attachmentsAreTrashedThroughTheAttachmentRoute() async throws {
        let (model, http) = try await make(
            view: .attachments, items: [entryJSON("at1", "scan.png", role: "view", attachment: true)])
        http.json("POST", "\(driveBase)/attachments", #"{"count":1,"denied":0}"#)
        await model.reload()
        #expect(await model.trash(ids: ["at1"]))
        let body = try jsonBody(try #require(http.requests("POST", "\(driveBase)/attachments").last))
        #expect(body["action"] as? String == "trash" && body["ids"] as? [String] == ["at1"])
        #expect(http.requests("POST", bulk).isEmpty)
    }

    @Test func aFailedActionIsRecordedAndOfflineIsNamed() async throws {
        let (model, http) = try await make(items: sample)
        http.fail("POST", bulk, .transport(.notConnectedToInternet))
        await model.reload()
        #expect(await model.trash(ids: ["f1"]) == false)
        #expect(model.lastError?.reason == .failed(.offline))
        model.clearError()
        #expect(model.lastError == nil)
    }

    // MARK: Navigation

    @Test func openingAFolderReloadsItsContentAndClearsSearchAndSelection() async throws {
        let (model, http) = try await make(items: sample)
        await model.reload()
        await model.updateSearch("x")
        model.selectedIDs = ["f1"]
        await model.open(folder: "d1")
        #expect(model.folderID == "d1" && model.selectedIDs.isEmpty && model.searchText.isEmpty)
        let query = queryItems(try #require(http.requests("GET", list).last))
        #expect(query["parent"] == "d1" && query["q"] == nil)
        await model.open(folder: nil)
        #expect(queryItems(try #require(http.requests("GET", list).last))["parent"] == nil)
    }
}

/// Holds one sleep until opened, to order concurrent calls.
actor Gate {
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false

    func wait() async {
        isWaiting = true
        await withCheckedContinuation { waiter = $0 }
    }

    func open() {
        waiter?.resume()
        waiter = nil
    }
}
