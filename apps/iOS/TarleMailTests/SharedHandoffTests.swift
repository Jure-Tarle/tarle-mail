import Foundation
import Testing
import TMFeatures
@testable import TarleMail

/// What the Share Extension leaves and how the app takes it over (plans/02 I5.5).
@MainActor
@Suite("Share handoff")
struct SharedHandoffTests {
    private static let old = "0A000000-0000-4000-8000-000000000001"
    private static let mail = "0A000000-0000-4000-8000-000000000002"
    private static let drive = "0A000000-0000-4000-8000-000000000003"
    private static let new = "0A000000-0000-4000-8000-000000000004"

    /// A `Shared` folder inside a private parent, so a test can see whether anything outside `Shared` was touched.
    private func directory() throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appending(path: "tm-handoff-\(UUID().uuidString)", directoryHint: .isDirectory)
        let url = parent.appending(path: "Shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// An item with `files` written into its incoming folder and committed, addressed to `destination`, as the extension
    /// leaves it.
    @discardableResult
    private func leave(
        _ id: String, files: [String] = [], text: String? = nil, to destination: SharedDestination, in directory: URL, age: Double = 0
    ) throws -> SharedManifest {
        let folder = SharedHandoff.incomingFolder(for: id, in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in files { try Data("contents of \(name)".utf8).write(to: folder.appending(path: name)) }
        let manifest = SharedManifest(
            id: id, createdAt: Date.now.addingTimeInterval(-age), title: nil, text: text, urls: ["https://example.com"], files: files
        ).addressed(to: destination)
        try SharedHandoff.commit(manifest, in: directory)
        return manifest
    }

    /// Writes a manifest as JSON by hand into the folder `name`, the way a crafted item would be.
    private func plant(folder name: String, manifestID: String, files: [String], in directory: URL) throws {
        let folder = directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let list = files.map { "\"\($0)\"" }.joined(separator: ",")
        let json = #"{"id":"\#(manifestID)","createdAt":"2026-11-01T10:00:00Z","urls":[],"files":[\#(list)],"target":"drive"}"#
        try Data(json.utf8).write(to: folder.appending(path: "manifest.json"))
    }

    private func age(_ url: URL, by seconds: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    @Test func aManifestFromBeforeTargetsExistedIsAMessage() throws {
        let directory = try directory()
        let folder = SharedHandoff.folder(for: Self.old, in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = #"{"id":"\#(Self.old)","createdAt":"2026-11-01T10:00:00Z","urls":[],"files":["a.pdf"],"text":"Hi"}"#
        try Data(json.utf8).write(to: folder.appending(path: "manifest.json"))
        #expect(SharedHandoff.pending(in: directory).map(\.id) == [Self.old])
        #expect(SharedHandoff.pendingDrive(in: directory).isEmpty)
    }

    @Test func messageAndDriveItemsAreListedApart() throws {
        let directory = try directory()
        try leave(Self.mail, files: ["a.pdf"], to: .mail, in: directory, age: 20)
        try leave(Self.drive, files: ["b.pdf"], to: .drive(account: "acct-ada", folder: "d-projects"), in: directory, age: 10)
        #expect(SharedHandoff.pending(in: directory).map(\.id) == [Self.mail])
        let drive = SharedHandoff.pendingDrive(in: directory)
        #expect(drive.map(\.id) == [Self.drive])
        #expect(drive[0].driveAccount == "acct-ada" && drive[0].driveFolder == "d-projects")
    }

    @Test func aDriveItemKeepsItsFilesAndDropsTextAndLinks() throws {
        let directory = try directory()
        let manifest = try leave(Self.drive, files: ["b.pdf"], text: "note", to: .drive(account: nil, folder: nil), in: directory)
        #expect(manifest.files == ["b.pdf"] && manifest.text == nil && manifest.urls.isEmpty)
        #expect(manifest.isForDrive && manifest.driveFolder == nil)
    }

    @Test func theImporterQueuesTheFilesIntoTheNamedFolderAndRemovesTheItem() async throws {
        let directory = try directory()
        try leave(Self.drive, files: ["a.pdf", "b.pdf"], to: .drive(account: "acct-ada", folder: "d-projects"), in: directory)
        try leave(Self.mail, files: ["c.pdf"], to: .mail, in: directory)
        var calls: [(files: [String], account: String?, folder: String?)] = []
        let queued = await SharedDriveImporter().run(in: directory) { files, account, folder in
            calls.append((files.map(\.lastPathComponent).sorted(), account, folder))
            #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            return true
        }
        #expect(queued == 1 && calls.count == 1)
        #expect(calls[0].files == ["a.pdf", "b.pdf"] && calls[0].account == "acct-ada" && calls[0].folder == "d-projects")
        #expect(SharedHandoff.pendingDrive(in: directory).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: SharedHandoff.folder(for: Self.drive, in: directory).path))
        // The message item is not the importer's.
        #expect(SharedHandoff.pending(in: directory).map(\.id) == [Self.mail])
    }

    @Test func anItemTheQueueCannotTakeYetStaysForTheNextRun() async throws {
        let directory = try directory()
        try leave(Self.drive, files: ["a.pdf"], to: .drive(account: nil, folder: nil), in: directory)
        let importer = SharedDriveImporter()
        let first = await importer.run(in: directory) { _, _, _ in false }
        #expect(first == 0 && SharedHandoff.pendingDrive(in: directory).count == 1)
        let second = await importer.run(in: directory) { _, _, _ in true }
        #expect(second == 1 && SharedHandoff.pendingDrive(in: directory).isEmpty)
    }

    @Test func anItemWhoseFilesAreGoneIsDroppedWithoutAnUpload() async throws {
        let directory = try directory()
        let manifest = try leave(Self.drive, files: ["a.pdf"], to: .drive(account: nil, folder: nil), in: directory)
        try FileManager.default.removeItem(at: SharedHandoff.folder(for: manifest.id, in: directory).appending(path: "a.pdf"))
        var called = false
        await SharedDriveImporter().run(in: directory) { _, _, _ in
            called = true
            return true
        }
        #expect(!called && SharedHandoff.pendingDrive(in: directory).isEmpty)
    }

    @Test func itemsAreImportedOldestFirstAndOnlyOnceWhenRunsOverlap() async throws {
        let directory = try directory()
        try leave(Self.new, files: ["n.pdf"], to: .drive(account: nil, folder: nil), in: directory, age: 1)
        try leave(Self.old, files: ["o.pdf"], to: .drive(account: nil, folder: nil), in: directory, age: 100)
        let importer = SharedDriveImporter()
        var order: [String] = []
        var isInside = false
        let first = Task { @MainActor in
            await importer.run(in: directory) { files, _, _ in
                order.append(files[0].lastPathComponent)
                isInside = true
                try? await Task.sleep(for: .milliseconds(150))
                return true
            }
        }
        #expect(await eventually { isInside })
        // A second run while the first is still going queues nothing.
        let overlapping = await importer.run(in: directory) { _, _, _ in true }
        #expect(overlapping == 0)
        #expect(await first.value == 2)
        #expect(order == ["o.pdf", "n.pdf"])
    }

    @Test func theLastDriveFolderIsKeptForTheExtension() throws {
        let defaults = isolatedDefaults()
        #expect(SharedDriveFolder.last(in: defaults) == nil)
        SharedDriveFolder(account: "acct-ada", id: "d-projects", name: "Projects").remember(in: defaults)
        #expect(SharedDriveFolder.last(in: defaults) == SharedDriveFolder(account: "acct-ada", id: "d-projects", name: "Projects"))
        SharedDriveFolder.forget(in: defaults)
        #expect(SharedDriveFolder.last(in: defaults) == nil)
    }

    // MARK: Crafted items

    @Test func aManifestThatNamesAnotherFolderIsIgnoredAndRemovesNothingOutside() async throws {
        let directory = try directory()
        let sibling = directory.deletingLastPathComponent().appending(path: "TarleMail", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sibling.appending(path: "keep.txt"))
        try plant(folder: Self.drive, manifestID: "../TarleMail", files: ["a.pdf"], in: directory)
        try plant(folder: "TarleMail", manifestID: "TarleMail", files: [], in: directory)
        // A valid UUID that is not the folder's own name is no better.
        try plant(folder: Self.mail, manifestID: Self.new, files: [], in: directory)

        #expect(SharedHandoff.pending(in: directory).isEmpty && SharedHandoff.pendingDrive(in: directory).isEmpty)
        var called = false
        await SharedDriveImporter().run(in: directory) { _, _, _ in
            called = true
            return true
        }
        SharedHandoff.remove("../TarleMail", in: directory)
        SharedHandoff.remove("..", in: directory)
        #expect(!called && exists(sibling.appending(path: "keep.txt")) && exists(directory))
    }

    @Test func fileNamesThatLeaveTheItemFolderAreRejected() async throws {
        let directory = try directory()
        let outside = directory.deletingLastPathComponent().appending(path: "x")
        try Data("secret".utf8).write(to: outside)
        try Data("secret".utf8).write(to: directory.appending(path: "outside.txt"))
        let names = ["../../x", "../outside.txt", "a/b", "..", ".", ".hidden", "manifest.json"]
        try plant(folder: Self.drive, manifestID: Self.drive, files: names, in: directory)
        let item = try #require(SharedHandoff.pendingDrive(in: directory).first)
        #expect(item.files.isEmpty)
        #expect(SharedHandoff.files(of: item, in: directory).isEmpty)
        var called = false
        await SharedDriveImporter().run(in: directory) { _, _, _ in
            called = true
            return true
        }
        // Nothing was queued; the item is dropped and the files it pointed at are untouched.
        #expect(!called && SharedHandoff.pendingDrive(in: directory).isEmpty)
        #expect(exists(outside) && exists(directory.appending(path: "outside.txt")))
    }

    @Test func aLinkInsideTheItemFolderThatLeavesItIsNotFollowed() throws {
        let directory = try directory()
        let target = directory.deletingLastPathComponent().appending(path: "secret.txt")
        try Data("secret".utf8).write(to: target)
        try plant(folder: Self.drive, manifestID: Self.drive, files: ["link.txt", "real.txt"], in: directory)
        let folder = SharedHandoff.folder(for: Self.drive, in: directory)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.txt"), withDestinationURL: target)
        try Data("ok".utf8).write(to: folder.appending(path: "real.txt"))
        let item = try #require(SharedHandoff.pendingDrive(in: directory).first)
        #expect(SharedHandoff.files(of: item, in: directory).map(\.lastPathComponent) == ["real.txt"])
    }

    @Test func aSharedFileNamedLikeTheManifestIsRenamed() {
        var used: Set<String> = []
        let names = ["manifest.json", "Manifest.JSON", ".hidden", "..", "", "report.pdf", "report.pdf"].map { proposed in
            let name = SharedHandoff.storageName(for: proposed) { used.contains($0) }
            used.insert(name)
            return name
        }
        #expect(names.allSatisfy(SharedHandoff.isSafe(fileName:)))
        #expect(Set(names).count == names.count)
        #expect(names[5] == "report.pdf" && names[6].hasSuffix("-report.pdf"))
        #expect(SharedHandoff.storageName(for: "manifest.json") { _ in false }.hasPrefix("file-"))
    }

    @Test func anItemAppearsOnlyOnceItsManifestIsInPlace() throws {
        let directory = try directory()
        let incoming = SharedHandoff.incomingFolder(for: Self.mail, in: directory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: incoming.appending(path: "a.pdf"))
        #expect(SharedHandoff.pending(in: directory).isEmpty)
        let manifest = SharedManifest(id: Self.mail, createdAt: .now, title: nil, text: "Hi", urls: [], files: ["a.pdf"]).addressed(to: .mail)
        try SharedHandoff.commit(manifest, in: directory)
        #expect(!exists(incoming) && SharedHandoff.pending(in: directory).map(\.id) == [Self.mail])
        #expect(exists(SharedHandoff.folder(for: Self.mail, in: directory).appending(path: "a.pdf")))
    }

    @Test func staleIncomingAndManifestlessFoldersAreCleanedAndOthersKept() throws {
        let directory = try directory()
        let staleIncoming = SharedHandoff.incomingFolder(for: Self.old, in: directory)
        let freshIncoming = SharedHandoff.incomingFolder(for: Self.mail, in: directory)
        let staleBare = directory.appending(path: Self.new, directoryHint: .isDirectory)
        for folder in [staleIncoming, freshIncoming, staleBare] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appending(path: "a.pdf"))
        }
        try leave(Self.drive, files: ["b.pdf"], to: .mail, in: directory)
        let completeFolder = SharedHandoff.folder(for: Self.drive, in: directory)
        for folder in [staleIncoming, staleBare, completeFolder] { try age(folder, by: 25 * 3600) }
        SharedHandoff.cleanUp(in: directory)
        #expect(!exists(staleIncoming) && !exists(staleBare))
        #expect(exists(freshIncoming) && exists(completeFolder))
    }

    @Test func theImporterCleansUpBeforeItImports() async throws {
        let directory = try directory()
        let staleIncoming = SharedHandoff.incomingFolder(for: Self.old, in: directory)
        try FileManager.default.createDirectory(at: staleIncoming, withIntermediateDirectories: true)
        try age(staleIncoming, by: 48 * 3600)
        await SharedDriveImporter().run(in: directory) { _, _, _ in true }
        #expect(!exists(staleIncoming))
    }

    @Test func signOutRemovesTheItemsOfThatAccountOnly() throws {
        let directory = try directory()
        try leave(Self.old, files: ["a.pdf"], to: .drive(account: "acct-ada", folder: nil), in: directory)
        try leave(Self.new, files: ["b.pdf"], to: .drive(account: "acct-bob", folder: nil), in: directory)
        try leave(Self.mail, files: ["c.pdf"], to: .mail, in: directory)
        SharedHandoff.remove(account: "acct-ada", isLastAccount: false, in: directory)
        #expect(SharedHandoff.pending(in: directory).map(\.id) == [Self.mail])
        #expect(SharedHandoff.pendingDrive(in: directory).map(\.id) == [Self.new])
        // Items that name no account go with the last account.
        SharedHandoff.remove(account: "acct-bob", isLastAccount: true, in: directory)
        #expect(SharedHandoff.pending(in: directory).isEmpty && SharedHandoff.pendingDrive(in: directory).isEmpty)
    }

    @Test func anItemForAnAccountThatIsNotSignedInGoesToNoOtherAccount() async throws {
        let (environment, session, _) = try await signedInEnvironment()
        #expect(SharedDriveImporter.session(for: nil, in: environment) === session)
        #expect(SharedDriveImporter.session(for: session.id.rawValue, in: environment) === session)
        #expect(SharedDriveImporter.session(for: "acct-gone", in: environment) == nil)
    }
}
