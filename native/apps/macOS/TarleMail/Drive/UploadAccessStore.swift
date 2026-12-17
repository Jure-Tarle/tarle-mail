import Foundation

/// Keeps the sandbox access to the files the user picked or dropped for as long as their upload is queued.
///
/// The upload queue stores plain file URLs (`UploadQueueModel`). In the sandbox such a URL works only while the app
/// holds the access the Open panel or the drop gave it, which ends with the process. So every picked URL is also
/// kept as an app-scoped security bookmark in a JSON file next to the queue, and ``restore()`` opens the access again
/// after a restart, before the queue runs. This avoids copying large files into the container. A file that was
/// moved or deleted meanwhile fails its upload as "file unavailable", and the user can retry or cancel it.
@MainActor
final class UploadAccessStore {
    private let fileURL: URL?
    private var bookmarks: [String: Data] = [:]
    private var open: [String: URL] = [:]
    private var isReleased = false

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
            let saved = try? JSONDecoder().decode([String: Data].self, from: data)
        {
            bookmarks = saved
        }
    }

    /// Takes over the access of `urls` (the folders and files the user chose) and remembers them for a restart.
    func retain(_ urls: [URL]) {
        for url in urls {
            let key = url.standardizedFileURL.path
            guard open[key] == nil else { continue }
            if url.startAccessingSecurityScopedResource() { open[key] = url }
            if let data = try? url.bookmarkData(options: .withSecurityScope) { bookmarks[key] = data }
        }
        save()
    }

    /// Opens the access of every remembered file again. Bookmarks that no longer resolve are dropped.
    func restore() {
        for (key, data) in bookmarks where open[key] == nil {
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
            else {
                bookmarks[key] = nil
                continue
            }
            if url.startAccessingSecurityScopedResource() { open[key] = url }
            if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) { bookmarks[key] = fresh }
        }
        save()
    }

    /// Lets go of what no queued file lies under any more.
    func prune(keeping queued: [URL]) {
        let paths = queued.map { $0.standardizedFileURL.path }
        for key in Array(bookmarks.keys) where !paths.contains(where: { $0 == key || $0.hasPrefix(key + "/") }) {
            open[key]?.stopAccessingSecurityScopedResource()
            open[key] = nil
            bookmarks[key] = nil
        }
        save()
    }

    /// Lets go of every file and forgets the bookmarks, in memory and on disk. For sign-out.
    func releaseAll() {
        for url in open.values { url.stopAccessingSecurityScopedResource() }
        open = [:]
        bookmarks = [:]
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        isReleased = true
    }

    private func save() {
        guard !isReleased else { return }
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(bookmarks) { try? data.write(to: fileURL, options: .atomic) }
    }
}
