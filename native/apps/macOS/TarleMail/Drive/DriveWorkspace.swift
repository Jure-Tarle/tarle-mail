import AppKit
import Foundation
import Observation
import TMFeatures
import TMServerAPI
import UniformTypeIdentifiers

/// What one window shows of Drive: the browser of the open place, and the dialogs, preview and sharing sheet on top of
/// it. The transfers belong to the account (``DriveTransfers``) and are shared by all windows.
@MainActor
@Observable
final class DriveWorkspace {
    enum Prompt: Identifiable, Equatable {
        case newFolder
        case move(ids: Set<String>)
        case deleteForGood(ids: Set<String>, label: String)

        var id: String {
            switch self {
            case .newFolder: "newFolder"
            case .move: "move"
            case .deleteForGood: "deleteForGood"
            }
        }
    }

    let session: AccountSession
    let transfers: DriveTransfers
    private(set) var browser: DriveBrowserModel
    private(set) var searchText = ""
    var prompt: Prompt?
    /// The row whose name is being edited in the table.
    var renamingID: String?
    var sharing: SharingModel?
    var previewURL: URL?
    var isPreparingPreview = false
    var showsTransfers = false
    /// A failure outside the browser's own actions (preview, download), for an alert.
    var notice: String?

    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(session: AccountSession, transfers: DriveTransfers, view: DriveView) {
        self.session = session
        self.transfers = transfers
        browser = DriveBrowserModel(session: session, view: view)
        start(browser)
    }

    /// The window leaves Drive or the account: stops following the upload queue and loading.
    func stop() {
        browser.stopFollowing()
        loadTask?.cancel()
    }

    private func start(_ browser: DriveBrowserModel) {
        browser.follow(transfers.uploads)
        loadTask = Task { await browser.reload() }
    }

    // MARK: Navigation

    var view: DriveView { browser.view }

    /// Opens a place of the sidebar, at its top level.
    func show(_ view: DriveView) {
        browser.stopFollowing()
        loadTask?.cancel()
        searchText = ""
        renamingID = nil
        let next = DriveBrowserModel(session: session, view: view)
        next.sortKey = browser.sortKey
        next.sortAscending = browser.sortAscending
        browser = next
        start(next)
    }

    func open(folder id: String?) {
        searchText = ""
        renamingID = nil
        let browser = browser
        loadTask?.cancel()
        loadTask = Task { await browser.open(folder: id) }
    }

    func reload() {
        let browser = browser
        loadTask?.cancel()
        loadTask = Task { await browser.reload() }
    }

    func updateSearch(_ text: String) {
        searchText = text
        let browser = browser
        Task { await browser.updateSearch(text) }
    }

    func setTypeFilter(_ filter: DriveTypeFilter) {
        let browser = browser
        Task { await browser.setTypeFilter(filter) }
    }

    /// Double click and Return on a row: a folder opens, a file previews.
    func activate(_ row: DriveRow) {
        if row.isFolder {
            guard !row.isTrashed else { return }
            open(folder: row.id)
        } else {
            quickLook(row)
        }
    }

    // MARK: Actions

    func createFolder(named name: String) {
        let browser = browser
        Task { await browser.createFolder(named: name) }
    }

    func rename(_ id: String, to name: String) {
        renamingID = nil
        let browser = browser
        guard browser.rows.first(where: { $0.id == id })?.entry.name != name else { return }
        Task { await browser.rename(id: id, to: name) }
    }

    func move(_ ids: Set<String>, to folderID: String?) {
        let browser = browser
        Task { await browser.move(ids: ids, to: folderID) }
    }

    func trash(_ ids: Set<String>) {
        let browser = browser
        Task { await browser.trash(ids: ids) }
    }

    func restore(_ ids: Set<String>) {
        let browser = browser
        Task { await browser.restore(ids: ids) }
    }

    func deleteForGood(_ ids: Set<String>) {
        let browser = browser
        Task { await browser.deletePermanently(ids: ids, confirmed: true) }
    }

    /// The confirmation names the item, or counts them (plans/01 M8.2).
    func askToDeleteForGood(_ ids: Set<String>) {
        let rows = browser.rows.filter { ids.contains($0.id) }
        guard !rows.isEmpty, browser.canPerform(.deletePermanently, on: ids) else { return }
        let label = rows.count == 1 ? rows[0].entry.name : String(localized: "\(rows.count) items")
        prompt = .deleteForGood(ids: ids, label: label)
    }

    func share(_ row: DriveRow) {
        guard row.allows(.share) else { return }
        sharing = SharingModel(session: session, item: row.entry)
    }

    // MARK: Transfers

    /// Files and folders the user dropped, pasted or picked go into the open folder.
    func upload(_ urls: [URL]) {
        guard browser.canAddItems, !urls.isEmpty else { return }
        let parent = browser.folderID
        let transfers = transfers
        showsTransfers = true
        Task { await transfers.upload(urls, into: parent) }
    }

    func chooseFilesToUpload() {
        guard browser.canAddItems else { return }
        #if DEBUG
        if let fixture = UITesting.uploadFixture() {
            upload([fixture])
            return
        }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Upload")
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in self?.upload(panel.urls) }
        }
    }

    /// "Download to…": the Save panel for one file, a folder to choose for several.
    func download(_ rows: [DriveRow]) {
        let files = rows.filter { $0.allows(.download) }
        guard let first = files.first else { return }
        let downloads = transfers.downloads
        let start = { (url: URL, entry: DriveEntry) in _ = downloads.download(entry, to: url) }
        if files.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = first.entry.name
            panel.canCreateDirectories = true
            panel.begin { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                start(url, first.entry)
                Task { @MainActor in self?.showsTransfers = true }
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = String(localized: "Download")
            panel.begin { [weak self] response in
                guard response == .OK, let folder = panel.url else { return }
                for row in files {
                    start(Self.freeURL(for: row.entry.name, in: folder), row.entry)
                }
                Task { @MainActor in self?.showsTransfers = true }
            }
        }
    }

    /// `name`, or `name 2`, `name 3`… when the file exists in `folder`.
    nonisolated static func freeURL(for name: String, in folder: URL) -> URL {
        let safe = DriveTransfers.safeName(name)
        var candidate = folder.appending(path: safe)
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Quick Look (space bar, context menu): the file is downloaded to the scratch folder first.
    func quickLook(_ row: DriveRow) {
        guard row.allows(.download), !isPreparingPreview else { return }
        isPreparingPreview = true
        let transfers = transfers
        Task {
            defer { isPreparingPreview = false }
            do {
                previewURL = try await transfers.fetch(row.entry)
            } catch is CancellationError {
                return
            } catch {
                notice = LoadFailure(error).message
            }
        }
    }

    /// The drag payload of a row: its id, and for a file the way to download it when the Finder asks for it.
    func dragItem(for row: DriveRow) -> DriveDragItem {
        let entry = row.entry
        let transfers = transfers
        let file = row.allows(.download)
            ? DriveDragItem.FilePromise { try await transfers.fetch(entry) }
            : nil
        return DriveDragItem(ids: [row.id], file: file)
    }
}
