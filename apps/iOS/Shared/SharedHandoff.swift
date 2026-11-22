import Foundation

/// What the Share Extension leaves for the app (plans/02 I5.5): one folder per shared item below `Shared/` in the
/// app group container, holding `manifest.json` and the files the manifest names. The app imports the folders on its
/// next start or when it becomes active, opens a composer with them and removes the folder.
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
}

enum SharedHandoff {
    /// `group.<bundle prefix>`: `com.tarle.mail.ios` and `com.tarle.mail.ios.share` both give `group.com.tarle.mail`.
    static var groupIdentifier: String? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let prefix = identifier.replacing(/\.ios(\.share)?$/, with: "")
        return prefix == identifier ? nil : "group." + prefix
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

    /// Complete items, oldest first.
    static func pending(in directory: URL) -> [SharedManifest] {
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
