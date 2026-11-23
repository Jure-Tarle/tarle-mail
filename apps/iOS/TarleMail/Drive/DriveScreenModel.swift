import Foundation
import Observation
import PhotosUI
import SwiftUI
import TMFeatures
import TMServerAPI
import UIKit

/// A file that is ready in the cache and waits for the user to put it somewhere.
struct DriveHandoff: Identifiable, Equatable {
    enum Mode {
        /// "Save to Files": the export sheet.
        case save
        /// "Send a Copy": the share sheet.
        case send
    }

    let id = UUID()
    var url: URL
    var name: String
    var mode: Mode
    /// The file was made for this hand-over and goes away after it.
    var isDisposable = true
}

/// What one Drive screen does beyond the browser model: the dialogs on top of the list, the way a file gets to the
/// preview, "Save to Files" and the share sheet, and what the user picks for upload. The transfers belong to the
/// account (``DriveTransfers``).
@MainActor
@Observable
final class DriveScreenModel {
    enum Prompt: Identifiable {
        case newFolder
        case rename(DriveRow)
        case move(ids: Set<String>)
        case deleteForGood(ids: Set<String>, label: String)
        /// A large upload on an expensive connection, waiting for the user's word.
        case cellular(staged: [URL], bytes: Int64)

        var id: String {
            switch self {
            case .newFolder: "newFolder"
            case .rename(let row): "rename:\(row.id)"
            case .move: "move"
            case .deleteForGood: "deleteForGood"
            case .cellular: "cellular"
            }
        }
    }

    enum Picker {
        case files
        case photos
        case camera
    }

    let browser: DriveBrowserModel
    let transfers: DriveTransfers
    var prompt: Prompt?
    var picker: Picker?
    var sharing: SharingModel?
    var preview: PreviewItem?
    var handoff: DriveHandoff?
    var isPreparing = false
    var showsTransfers = false
    var isSelecting = false {
        didSet { if !isSelecting { browser.selectedIDs = [] } }
    }
    /// A failure outside the browser's own actions (preview, download, upload), for an alert.
    var notice: String?

    /// Counts the loads that finished. The browser keeps its items out of observation, so a load that changes only
    /// them (a new folder, a rename) would not redraw the list; ``rows`` reads this to be redrawn.
    private(set) var revision = 0

    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var followTask: Task<Void, Never>?

    init(browser: DriveBrowserModel, transfers: DriveTransfers) {
        self.browser = browser
        self.transfers = transfers
    }

    var view: DriveView { browser.view }

    /// The rows of the listing; changes whenever a load finished.
    var rows: [DriveRow] {
        _ = revision
        return browser.rows
    }

    // MARK: Lifecycle

    /// Loads the listing, and again whenever an upload finishes.
    func start() async {
        followTask?.cancel()
        let completions = transfers.uploads.completions()
        followTask = Task { [weak self] in
            for await _ in completions { await self?.reload() }
        }
        await reload()
    }

    func stop() {
        followTask?.cancel()
        followTask = nil
        prepareTask?.cancel()
    }

    func reload() async {
        await browser.reload()
        revision += 1
    }

    func search(_ text: String) async {
        await browser.updateSearch(text)
        revision += 1
    }

    func setTypeFilter(_ filter: DriveTypeFilter) async {
        await browser.setTypeFilter(filter)
        revision += 1
    }

    /// Runs a browser action, then redraws the list. True when the action went through.
    @discardableResult
    private func perform(_ call: () async -> Bool) async -> Bool {
        let done = await call()
        revision += 1
        return done
    }

    // MARK: Actions

    func createFolder(named name: String) {
        let browser = browser
        Task { await perform { await browser.createFolder(named: name) } }
    }

    func rename(_ row: DriveRow, to name: String) {
        guard row.entry.name != name else { return }
        let browser = browser
        Task { await perform { await browser.rename(id: row.id, to: name) } }
    }

    func move(_ ids: Set<String>, to folderID: String?) {
        let browser = browser
        Task {
            if await perform({ await browser.move(ids: ids, to: folderID) }) { isSelecting = false }
        }
    }

    func trash(_ ids: Set<String>) {
        run(.trash, ids)
    }

    func restore(_ ids: Set<String>) {
        run(.restore, ids)
    }

    private func run(_ action: DriveAction, _ ids: Set<String>) {
        let browser = browser
        guard checked(action, ids) else { return }
        Task {
            let done = await perform { action == .trash ? await browser.trash(ids: ids) : await browser.restore(ids: ids) }
            if done { isSelecting = false }
        }
    }

    /// The confirmation names the item, or counts them (plans/02 I8.2).
    func askToDeleteForGood(_ ids: Set<String>) {
        guard checked(.deletePermanently, ids) else { return }
        let rows = browser.rows.filter { ids.contains($0.id) }
        let label = rows.count == 1 ? rows[0].entry.name : String(localized: "\(rows.count) items")
        prompt = .deleteForGood(ids: ids, label: label)
    }

    func deleteForGood(_ ids: Set<String>) {
        let browser = browser
        Task {
            if await perform({ await browser.deletePermanently(ids: ids, confirmed: true) }) { isSelecting = false }
        }
    }

    /// Opens the move sheet when the action is open for every chosen row.
    func askToMove(_ ids: Set<String>) {
        guard checked(.move, ids) else { return }
        prompt = .move(ids: ids)
    }

    func share(_ row: DriveRow) {
        guard checked(.share, [row.id]) else { return }
        sharing = SharingModel(session: browser.session, item: row.entry)
    }

    /// Says why an action is closed (an alert) and answers false; true when it is open.
    private func checked(_ action: DriveAction, _ ids: Set<String>) -> Bool {
        let rows = browser.rows.filter { ids.contains($0.id) }
        guard let reason = DriveAvailability.reason(for: action, rows: rows) else { return true }
        notice = reason
        return false
    }

    // MARK: Opening and handing over files

    /// Tap on a row: a folder opens through `openFolder`, a file goes to the preview.
    func openFile(_ row: DriveRow) {
        guard !row.isFolder else { return }
        guard row.allows(.download) else {
            notice = DriveAvailability.reason(for: .download, rows: [row])
            return
        }
        prepare(row) { [self] url in preview = PreviewItem(url: url) }
    }

    func saveToFiles(_ row: DriveRow) {
        prepare(row) { [self] url in handoff = DriveHandoff(url: url, name: row.entry.name, mode: .save) }
    }

    func sendCopy(_ row: DriveRow) {
        prepare(row) { [self] url in handoff = DriveHandoff(url: url, name: row.entry.name, mode: .send) }
    }

    /// Downloads the file into the cache, then hands the file to `done`. Cancel by ``cancelPreparing()``.
    private func prepare(_ row: DriveRow, done: @escaping (URL) -> Void) {
        guard row.allows(.download), !isPreparing else { return }
        isPreparing = true
        let transfers = transfers
        prepareTask = Task {
            defer { isPreparing = false }
            do {
                done(try await transfers.fetch(row.entry))
            } catch is CancellationError {
                return
            } catch {
                notice = LoadFailure(error).userMessage
            }
        }
    }

    func cancelPreparing() {
        prepareTask?.cancel()
    }

    // MARK: Upload

    /// "Upload from Files": the document picker. A UI test launched with `-uiDriveUploadFile` sends a fixture file instead.
    func chooseFiles() {
        #if DEBUG
        if let fixture = UITestFixtures.driveUploadFixture() {
            importFiles([fixture])
            return
        }
        #endif
        picker = .files
    }

    /// What the picker of Files returned; folders are allowed.
    func importFiles(_ urls: [URL]) {
        guard browser.canAddItems, !urls.isEmpty else { return }
        Task { await stageAndQueue(urls) }
    }

    func importPhotos(_ items: [PhotosPickerItem]) {
        guard browser.canAddItems, !items.isEmpty else { return }
        Task {
            var files: [URL] = []
            for (index, item) in items.enumerated() {
                do {
                    guard let media = try await item.loadTransferable(type: PickedMedia.self) else { continue }
                    let ext = media.url.pathExtension
                    let name = "Photo \(Self.stamp())" + (items.count > 1 ? " (\(index + 1))" : "") + (ext.isEmpty ? "" : ".\(ext)")
                    let target = try DriveStaging.newFile(named: name)
                    try FileManager.default.moveItem(at: media.url, to: target)
                    files.append(target)
                } catch {
                    notice = LoadFailure(error).userMessage
                }
            }
            await stageAndQueue(files)
        }
    }

    func importCamera(_ image: UIImage) {
        guard browser.canAddItems, let data = image.jpegData(compressionQuality: 0.9) else { return }
        Task {
            do {
                let file = try DriveStaging.newFile(named: "Photo \(Self.stamp()).jpg")
                try data.write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
                await stageAndQueue([file])
            } catch {
                notice = LoadFailure(error).userMessage
            }
        }
    }

    /// The time in a file name: no colons, which the Files app does not like.
    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: .now)
    }

    private func stageAndQueue(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        do {
            let staged = try await transfers.stage(urls)
            let bytes = DriveTransfers.size(of: staged)
            if bytes >= DriveTransfers.cellularNoticeBytes, transfers.isOnExpensiveNetwork {
                prompt = .cellular(staged: staged, bytes: bytes)
            } else {
                await queue(staged)
            }
        } catch {
            notice = LoadFailure(error).userMessage
        }
    }

    func queue(_ staged: [URL]) async {
        showsTransfers = true
        await transfers.upload(staged, into: browser.folderID)
    }
}

/// A photo or video the picker handed over, already copied out of the picker's temporary file.
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let target = try DriveStaging.newFile(named: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: target)
            return PickedMedia(url: target)
        }
    }
}
