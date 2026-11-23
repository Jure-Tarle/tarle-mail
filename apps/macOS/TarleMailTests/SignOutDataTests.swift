import Foundation
import Testing
import TMFeatures
import TMModel
@testable import TarleMail

/// Signing out leaves no file of the account behind (plans/01 M2.2 acceptance 1, plans/04 Q4.5), and no file of
/// another account is touched.
@MainActor
@Suite("Sign-out data")
struct SignOutDataTests {
    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "SignOutDataTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func signOutRemovesTheAccountsFilesAndKeepsTheOtherAccountsData() async throws {
        let server = FakeServer()
        let (app, ada) = try await signedInApp(server: server)
        let grace = try await app.environment.signIn(with: server.credential(email: "grace@example.test", keyKind: .device))
        let configuration = app.environment.configuration
        let adaDirectory = configuration.directory(for: ada.id)
        let graceDirectory = configuration.directory(for: grace.id)

        // Drive: queue and bookmark files in the account directories, a download in the scratch folder.
        let adaTransfers = app.drive.transfers(for: ada)
        let graceTransfers = app.drive.transfers(for: grace)
        let picked = scratch().appending(path: "picked.txt")
        try write("data", to: picked)
        await adaTransfers.upload([picked], into: nil)
        await graceTransfers.upload([picked], into: nil)
        try write("nested", to: adaDirectory.appending(path: "Other/Nested/file.bin"))
        try write("nested", to: graceDirectory.appending(path: "Other/Nested/file.bin"))
        try write("preview", to: adaTransfers.scratch.appending(path: "x/Report.pdf"))
        try write("preview", to: graceTransfers.scratch.appending(path: "x/Report.pdf"))
        #expect(exists(adaDirectory.appending(path: "DriveUploadAccess.json")))

        // Compose snapshots of both accounts.
        let draft = Draft(subject: "Plan", textBody: "Text", messageId: "<m@example.test>", updatedAt: .now)
        let adaWindow = UUID()
        let graceWindow = UUID()
        app.snapshots.save(draft, for: adaWindow, account: ada.id.rawValue)
        app.snapshots.save(draft, for: graceWindow, account: grace.id.rawValue)

        await app.accounts.remove(ada.id)

        #expect(!exists(adaDirectory))
        #expect(!exists(adaTransfers.scratch))
        #expect(adaTransfers.uploads.items.isEmpty)
        #expect(app.snapshots.load(adaWindow, account: ada.id.rawValue) == nil)
        // Nothing is written for the account any more, not even by a late upload.
        await adaTransfers.upload([picked], into: nil)
        #expect(!exists(adaDirectory))

        #expect(exists(graceDirectory.appending(path: "DriveUploads.json")))
        #expect(exists(graceDirectory.appending(path: "DriveUploadAccess.json")))
        #expect(exists(graceDirectory.appending(path: "Other/Nested/file.bin")))
        #expect(exists(graceTransfers.scratch.appending(path: "x/Report.pdf")))
        #expect(app.snapshots.load(graceWindow, account: grace.id.rawValue) != nil)
        #expect(graceTransfers.uploads.items.count == 1)
        #expect(app.environment.sessions.map(\.id) == [grace.id])
    }

    @Test func snapshotsAreKeptPerAccount() {
        let store = ComposeSnapshotStore(directory: scratch())
        let draft = Draft(subject: "Plan", textBody: "Text", messageId: "<m@example.test>", updatedAt: .now)
        let id = UUID()
        store.save(draft, for: id, account: "a")
        store.save(draft, for: id, account: "b")
        store.removeAll(of: "a")
        #expect(store.load(id, account: "a") == nil)
        #expect(store.load(id, account: "b") != nil)
        store.prune(olderThan: 0, now: .now.addingTimeInterval(60))
        #expect(store.load(id, account: "b") == nil)
    }
}
