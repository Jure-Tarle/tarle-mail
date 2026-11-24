import Foundation
import Testing
@testable import TarleMail

/// What the Share Extension leaves and how the app takes it over (plans/02 I5.5).
@MainActor
@Suite("Share handoff")
struct SharedHandoffTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tm-handoff-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// An item with `files` written into its folder, addressed to `destination`, as the extension leaves it.
    @discardableResult
    private func leave(
        _ id: String, files: [String] = [], text: String? = nil, to destination: SharedDestination, in directory: URL, age: Double = 0
    ) throws -> SharedManifest {
        let folder = SharedHandoff.folder(for: id, in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in files { try Data("contents of \(name)".utf8).write(to: folder.appending(path: name)) }
        let manifest = SharedManifest(
            id: id, createdAt: Date.now.addingTimeInterval(-age), title: nil, text: text, urls: ["https://example.com"], files: files
        ).addressed(to: destination)
        try SharedHandoff.write(manifest, in: directory)
        return manifest
    }

    @Test func aManifestFromBeforeTargetsExistedIsAMessage() throws {
        let directory = try directory()
        let folder = SharedHandoff.folder(for: "old", in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = #"{"id":"old","createdAt":"2026-11-01T10:00:00Z","urls":[],"files":["a.pdf"],"text":"Hi"}"#
        try Data(json.utf8).write(to: folder.appending(path: "manifest.json"))
        #expect(SharedHandoff.pending(in: directory).map(\.id) == ["old"])
        #expect(SharedHandoff.pendingDrive(in: directory).isEmpty)
    }

    @Test func messageAndDriveItemsAreListedApart() throws {
        let directory = try directory()
        try leave("mail", files: ["a.pdf"], to: .mail, in: directory, age: 20)
        try leave("drive", files: ["b.pdf"], to: .drive(account: "acct-ada", folder: "d-projects"), in: directory, age: 10)
        #expect(SharedHandoff.pending(in: directory).map(\.id) == ["mail"])
        let drive = SharedHandoff.pendingDrive(in: directory)
        #expect(drive.map(\.id) == ["drive"])
        #expect(drive[0].driveAccount == "acct-ada" && drive[0].driveFolder == "d-projects")
    }

    @Test func aDriveItemKeepsItsFilesAndDropsTextAndLinks() throws {
        let directory = try directory()
        let manifest = try leave("drive", files: ["b.pdf"], text: "note", to: .drive(account: nil, folder: nil), in: directory)
        #expect(manifest.files == ["b.pdf"] && manifest.text == nil && manifest.urls.isEmpty)
        #expect(manifest.isForDrive && manifest.driveFolder == nil)
    }

    @Test func theImporterQueuesTheFilesIntoTheNamedFolderAndRemovesTheItem() async throws {
        let directory = try directory()
        try leave("drive", files: ["a.pdf", "b.pdf"], to: .drive(account: "acct-ada", folder: "d-projects"), in: directory)
        try leave("mail", files: ["c.pdf"], to: .mail, in: directory)
        var calls: [(files: [String], account: String?, folder: String?)] = []
        let queued = await SharedDriveImporter().run(in: directory) { files, account, folder in
            calls.append((files.map(\.lastPathComponent).sorted(), account, folder))
            #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            return true
        }
        #expect(queued == 1 && calls.count == 1)
        #expect(calls[0].files == ["a.pdf", "b.pdf"] && calls[0].account == "acct-ada" && calls[0].folder == "d-projects")
        #expect(SharedHandoff.pendingDrive(in: directory).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: SharedHandoff.folder(for: "drive", in: directory).path))
        // The message item is not the importer's.
        #expect(SharedHandoff.pending(in: directory).map(\.id) == ["mail"])
    }

    @Test func anItemTheQueueCannotTakeYetStaysForTheNextRun() async throws {
        let directory = try directory()
        try leave("drive", files: ["a.pdf"], to: .drive(account: nil, folder: nil), in: directory)
        let importer = SharedDriveImporter()
        let first = await importer.run(in: directory) { _, _, _ in false }
        #expect(first == 0 && SharedHandoff.pendingDrive(in: directory).count == 1)
        let second = await importer.run(in: directory) { _, _, _ in true }
        #expect(second == 1 && SharedHandoff.pendingDrive(in: directory).isEmpty)
    }

    @Test func anItemWhoseFilesAreGoneIsDroppedWithoutAnUpload() async throws {
        let directory = try directory()
        let manifest = try leave("drive", files: ["a.pdf"], to: .drive(account: nil, folder: nil), in: directory)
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
        try leave("new", files: ["n.pdf"], to: .drive(account: nil, folder: nil), in: directory, age: 1)
        try leave("old", files: ["o.pdf"], to: .drive(account: nil, folder: nil), in: directory, age: 100)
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
    }
}
