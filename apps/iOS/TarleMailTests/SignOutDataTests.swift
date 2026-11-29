import Foundation
import Testing
import TMFeatures
import TMModel
@testable import TarleMail

/// Signing out leaves no file of the account behind (plans/02 I2.2, plans/04 Q4.5), and no file of another account is
/// touched.
@MainActor
@Suite("Sign-out data")
struct SignOutDataTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "tm-signout-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func draft() -> Draft {
        Draft(subject: "Plan", textBody: "Text", messageId: "<m@example.com>", updatedAt: .now)
    }

    @Test func signOutRemovesTheAccountsFilesAndKeepsTheOtherAccountsData() async throws {
        let (environment, session, _) = try await signedInEnvironment()
        let other = AccountID(rawValue: "acct-other")
        let root = folder()
        let drive = DriveHub(environment: environment, scratch: root.appending(path: "scratch"))
        let vault = ComposeVault(directory: root.appending(path: "ComposeDrafts"))
        let compose = ComposeCoordinator(toasts: ToastCenter(), vault: vault)
        let cache = AttachmentCache(directory: root.appending(path: "Attachments"))
        environment.onSignOut = { await SignOutCleanup(drive: drive, compose: compose, attachments: cache).run($0) }
        let directory = environment.configuration.directory(for: session.id)

        // Drive: queue file, staged copy, a download in the scratch folder.
        let transfers = drive.transfers(for: session)
        let picked = root.appending(path: "picked.txt")
        try write("data", to: picked)
        let staged = try await transfers.stage([picked])
        await transfers.upload(staged, into: nil)
        try write("preview", to: transfers.scratch.appending(path: "x/Report.pdf"))
        try write("nested", to: directory.appending(path: "Other/Nested/file.bin"))
        #expect(exists(directory.appending(path: "DriveUploads.json")))

        // Drafts and an open composer of the account and of another one.
        let mine = UUID()
        let theirs = UUID()
        vault.write(draft(), account: session.id, id: mine)
        vault.write(draft(), account: other, id: theirs)
        let request = ComposeRequest(id: mine, account: session.id, kind: .resume)
        _ = compose.session(for: request, account: session)
        #expect(compose.isOpen(try #require(compose.sessions[mine])))

        // Offline attachment copies.
        let blob = BlobRef(kind: .attachment, id: "x1")
        try write("a", to: cache.url(account: session.id, blob: blob, name: "plan.pdf"))
        try write("b", to: cache.url(account: other, blob: blob, name: "plan.pdf"))
        cache.setLooked(["m1"], account: session.id)

        _ = try await environment.signOut(session.id)

        #expect(!exists(directory))
        #expect(!exists(transfers.scratch))
        #expect(transfers.uploads.items.isEmpty)
        #expect(vault.read(mine) == nil)
        #expect(compose.sessions[mine] == nil)
        #expect(cache.cached(account: session.id, blob: blob, name: "plan.pdf") == nil)
        #expect(cache.looked(account: session.id).isEmpty)

        #expect(vault.read(theirs) != nil)
        #expect(cache.cached(account: other, blob: blob, name: "plan.pdf") != nil)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func signOutRemovesTheSharedItemsAndTheLastDriveFolderOfTheAccount() async throws {
        let (environment, session, _) = try await signedInEnvironment()
        let root = folder()
        let shared = root.appending(path: "Shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let mine = "0B000000-0000-4000-8000-000000000001"
        let theirs = "0B000000-0000-4000-8000-000000000002"
        for (id, account) in [(mine, session.id.rawValue), (theirs, "acct-other")] {
            let incoming = SharedHandoff.incomingFolder(for: id, in: shared)
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: incoming.appending(path: "a.pdf"))
            let manifest = SharedManifest(id: id, createdAt: .now, title: nil, text: nil, urls: [], files: ["a.pdf"])
            try SharedHandoff.commit(manifest.addressed(to: .drive(account: account, folder: nil)), in: shared)
        }
        let defaults = isolatedDefaults()
        SharedDriveFolder(account: session.id.rawValue, id: "d1", name: "Projects").remember(in: defaults)
        let drive = DriveHub(environment: environment, scratch: root.appending(path: "scratch"))
        let compose = ComposeCoordinator(toasts: ToastCenter(), vault: ComposeVault(directory: root.appending(path: "ComposeDrafts")))
        var cleanup = SignOutCleanup(drive: drive, compose: compose, attachments: AttachmentCache(directory: root.appending(path: "Attachments")))
        cleanup.sharedDirectory = shared
        cleanup.sharedDefaults = defaults
        cleanup.hasOtherAccounts = { true }
        await cleanup.run(session.id)

        #expect(SharedHandoff.pendingDrive(in: shared).map(\.id) == [theirs])
        #expect(SharedDriveFolder.last(in: defaults) == nil)

        // The folder of another account stays.
        SharedDriveFolder(account: "acct-other", id: "d2", name: "Other").remember(in: defaults)
        await cleanup.run(session.id)
        #expect(SharedDriveFolder.last(in: defaults)?.account == "acct-other")
        try? FileManager.default.removeItem(at: root)
    }

    @Test func theDraftFolderIsExcludedFromBackup() throws {
        let vault = ComposeVault(directory: folder().appending(path: "ComposeDrafts"))
        vault.write(draft(), account: AccountID(rawValue: "a"), id: UUID())
        let values = try vault.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        try? FileManager.default.removeItem(at: vault.directory.deletingLastPathComponent())
    }
}
