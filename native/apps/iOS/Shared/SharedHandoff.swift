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

    static func forget(in defaults: UserDefaults? = SharedHandoff.defaults) {
        defaults?.removeObject(forKey: key)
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

    static let manifestName = "manifest.json"
    /// Items still being written; the extension moves one to its final folder once the manifest is in it.
    static let incomingPrefix = ".incoming-"
    /// How long a half-written item may lie around before the app removes it.
    static let staleAfter: TimeInterval = 24 * 3600

    /// An item id is the UUID the extension generated: nothing the app builds a path from may contain more.
    static func isValid(id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    /// A file name that stays a single path component inside the item folder and cannot replace the manifest.
    static func isSafe(fileName name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.contains("/") && !name.contains("\0") && name != "." && name != ".."
            && !name.hasPrefix(".") && name.lowercased() != manifestName
    }

    /// The name a shared file is stored under: its own name when that is safe, else a generated one that keeps the
    /// extension. `taken` tells whether the name is already used in the folder.
    static func storageName(for proposed: String, taken: (String) -> Bool) -> String {
        var name = proposed
        if !isSafe(fileName: name) {
            let tail = URL(fileURLWithPath: proposed).pathExtension
            name = "file-" + UUID().uuidString.prefix(8) + (tail.isEmpty ? "" : "." + tail)
        }
        if taken(name) { name = UUID().uuidString.prefix(8) + "-" + name }
        return name
    }

    /// The final folder of an item. Callers pass a validated id.
    static func folder(for id: String, in directory: URL) -> URL {
        directory.appending(path: id, directoryHint: .isDirectory)
    }

    /// Where the extension writes an item until it is complete.
    static func incomingFolder(for id: String, in directory: URL) -> URL {
        directory.appending(path: incomingPrefix + id, directoryHint: .isDirectory)
    }

    /// Writes the manifest of an item whose files are already in its incoming folder, then moves the folder to its final
    /// place in one step: the app never sees an item without its manifest.
    static func commit(_ manifest: SharedManifest, in directory: URL) throws {
        guard isValid(id: manifest.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        let incoming = incomingFolder(for: manifest.id, in: directory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: incoming.appending(path: manifestName), options: .atomic)
        try FileManager.default.moveItem(at: incoming, to: folder(for: manifest.id, in: directory))
    }

    /// Complete items for a message, oldest first.
    static func pending(in directory: URL) -> [SharedManifest] {
        all(in: directory).filter { !$0.isForDrive }
    }

    /// Complete items for Drive, oldest first.
    static func pendingDrive(in directory: URL) -> [SharedManifest] {
        all(in: directory).filter(\.isForDrive)
    }

    /// Items whose manifest names its own folder with a valid id; file names that could leave the folder are dropped.
    private static func all(in directory: URL) -> [SharedManifest] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> SharedManifest? in
            let name = folder.lastPathComponent
            guard isValid(id: name),
                var manifest = (try? Data(contentsOf: folder.appending(path: manifestName))).flatMap({ try? decoder.decode(SharedManifest.self, from: $0) }),
                manifest.id == name
            else { return nil }
            manifest.files = manifest.files.filter(isSafe(fileName:))
            return manifest
        }.sorted { $0.createdAt < $1.createdAt }
    }

    /// The files of an item that exist and lie inside its folder, with symbolic links resolved.
    static func files(of manifest: SharedManifest, in directory: URL) -> [URL] {
        guard isValid(id: manifest.id) else { return [] }
        let folder = folder(for: manifest.id, in: directory)
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return manifest.files.filter(isSafe(fileName:)).compactMap { name in
            let url = folder.appending(path: name)
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(root), FileManager.default.fileExists(atPath: resolved.path) else { return nil }
            return url
        }
    }

    /// Removes an item, whether it is complete or still incoming. An id that is not a UUID removes nothing.
    static func remove(_ id: String, in directory: URL) {
        guard isValid(id: id) else { return }
        try? FileManager.default.removeItem(at: folder(for: id, in: directory))
        try? FileManager.default.removeItem(at: incomingFolder(for: id, in: directory))
    }

    /// Removes the leftovers of interrupted shares: incoming folders and folders without a manifest older than
    /// ``staleAfter``, and anything else in the directory that is not an item.
    static func cleanUp(in directory: URL, now: Date = .now) {
        let fileManager = FileManager.default
        let entries = (try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [])) ?? []
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard now.timeIntervalSince(modified) > staleAfter else { continue }
            let hasManifest = fileManager.fileExists(atPath: entry.appending(path: manifestName).path)
            if entry.lastPathComponent.hasPrefix(incomingPrefix) || !hasManifest {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    /// Removes the items addressed to a signed-out account. With `isLastAccount` the items that name no account go too,
    /// since they would open in an account that is no longer there.
    static func remove(account: String, isLastAccount: Bool, in directory: URL) {
        for item in all(in: directory) where item.driveAccount == account || (isLastAccount && item.driveAccount == nil) {
            remove(item.id, in: directory)
        }
    }
}
