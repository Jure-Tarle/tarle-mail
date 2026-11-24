import Foundation

/// What the Share Extension leaves for the app (plans/02 I5.5): one folder per shared item below `Shared/` in the
/// app group container, holding `manifest.json` and the files the manifest names. The app imports the folders on its
/// next start or when it becomes active and removes the folder: a `mail` item opens a composer, a `drive` item goes
/// into the Drive upload queue.
///
/// The extension and the app compile this file both, so the format has one definition. Files are copied, never
/// loaded into memory, which keeps the extension below its memory limit.
struct SharedManifest: Codable, Equatable, Identifiable {
    var id: String
    var createdAt: Date
    var title: String?
    var text: String?
    var urls: [String]
    /// File names inside the item's folder.
    var files: [String]
    /// What the app does with the item. A manifest from before this field existed has none and is a message.
    var target: SharedTarget?
    /// For a `drive` item: the account and the folder the files go into (nil folder: the top level of My Files). Without an
    /// account the app uses the active one.
    var driveAccount: String?
    var driveFolder: String?

    var isForDrive: Bool { target == .drive }
}

enum SharedTarget: String, Codable, Equatable {
    case mail
    case drive
}

/// What the user chose in the Share Extension.
enum SharedDestination: Equatable {
    case mail
    /// `folder` nil is the top level of My Files.
    case drive(account: String?, folder: String?)
}

extension SharedManifest {
    /// The manifest as it is written once the user chose: a Drive item carries only its files.
    func addressed(to destination: SharedDestination) -> SharedManifest {
        var manifest = self
        switch destination {
        case .mail:
            manifest.target = .mail
        case .drive(let account, let folder):
            manifest.target = .drive
            manifest.driveAccount = account
            manifest.driveFolder = folder
            manifest.text = nil
            manifest.urls = []
        }
        return manifest
    }
}

/// The Drive folder the user last saved a shared item into, kept in the app group so the extension can offer it again.
/// The app records it when a shared item is imported; the extension reads it.
struct SharedDriveFolder: Codable, Equatable {
    var account: String
    /// Nil for the top level of My Files.
    var id: String?
    var name: String

    private static let key = "tm.share.lastDriveFolder"

    static func last(in defaults: UserDefaults? = SharedHandoff.defaults) -> SharedDriveFolder? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(SharedDriveFolder.self, from: $0) }
    }

    func remember(in defaults: UserDefaults? = SharedHandoff.defaults) {
        defaults?.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

enum SharedHandoff {
    /// `group.<bundle prefix>`: `com.tarle.mail.ios` and `com.tarle.mail.ios.share` both give `group.com.tarle.mail`.
    static var groupIdentifier: String? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let prefix = identifier.replacing(/\.ios(\.share)?$/, with: "")
        return prefix == identifier ? nil : "group." + prefix
    }

    /// Small settings both processes see; nil without the app group.
    static var defaults: UserDefaults? {
        groupIdentifier.flatMap { UserDefaults(suiteName: $0) }
    }

    /// The folder both processes see. Without the app group (an unsigned build has no team to register it with) the
    /// app falls back to its own container, which the extension cannot reach: sharing then stays unavailable but
    /// nothing breaks.
    static func directory(createIfNeeded: Bool = true) -> URL? {
        let fileManager = FileManager.default
        guard let group = groupIdentifier, let base = fileManager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return nil
        }
        let directory = base.appending(path: "Shared", directoryHint: .isDirectory)
        if createIfNeeded {
            try? fileManager.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        return directory
    }

    static func folder(for id: String, in directory: URL) -> URL {
        directory.appending(path: id, directoryHint: .isDirectory)
    }

    /// Writes the manifest of an item whose files are already in its folder.
    static func write(_ manifest: SharedManifest, in directory: URL) throws {
        let folder = folder(for: manifest.id, in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Written last and atomically: an item without a manifest is a half-written one and is ignored.
        try encoder.encode(manifest).write(to: folder.appending(path: "manifest.json"), options: .atomic)
    }

    /// Complete items for a message, oldest first.
    static func pending(in directory: URL) -> [SharedManifest] {
        all(in: directory).filter { !$0.isForDrive }
    }

    /// Complete items for Drive, oldest first.
    static func pendingDrive(in directory: URL) -> [SharedManifest] {
        all(in: directory).filter(\.isForDrive)
    }

    private static func all(in directory: URL) -> [SharedManifest] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            (try? Data(contentsOf: folder.appending(path: "manifest.json"))).flatMap { try? decoder.decode(SharedManifest.self, from: $0) }
        }.sorted { $0.createdAt < $1.createdAt }
    }

    static func remove(_ id: String, in directory: URL) {
        try? FileManager.default.removeItem(at: folder(for: id, in: directory))
    }
}
