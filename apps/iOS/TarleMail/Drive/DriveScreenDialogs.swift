import PhotosUI
import SwiftUI
import TMFeatures
import TMServerAPI
import UniformTypeIdentifiers

/// The alerts, sheets and pickers that sit on top of a Drive screen.
struct DriveScreenDialogs: ViewModifier {
    let model: DriveScreenModel
    @Binding var promptText: String
    @State private var photoSelection: [PhotosPickerItem] = []

    private var browser: DriveBrowserModel { model.browser }

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .alert(
                promptTitle, isPresented: alertBinding, presenting: model.prompt,
                actions: { prompt in promptActions(prompt) }, message: { prompt in promptMessage(prompt) }
            )
            .alert(
                "Drive", isPresented: problemBinding,
                actions: {
                    Button("OK") {
                        browser.clearError()
                        model.notice = nil
                    }
                },
                message: { Text(verbatim: problem ?? "") }
            )
            .sheet(isPresented: moveBinding) {
                if case .move(let ids) = model.prompt {
                    MoveSheet(browser: browser, ids: ids) { target in model.move(ids, to: target) }
                }
            }
            .sheet(isPresented: sharingBinding) {
                if let sharing = model.sharing {
                    SharingSheet(model: sharing) { model.sharing = nil }
                }
            }
            .sheet(isPresented: $model.showsTransfers) {
                TransfersSheet(transfers: model.transfers)
            }
            .fullScreenCover(item: $model.preview, onDismiss: nil) { item in
                QuickLookPreview(url: item.url) { model.preview = nil }
                    .ignoresSafeArea()
            }
            .fileImporter(isPresented: pickerBinding(.files), allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.importFiles(urls) }
            }
            .photosPicker(
                isPresented: pickerBinding(.photos), selection: $photoSelection, matching: .any(of: [.images, .videos]))
            .onChange(of: photoSelection) { _, items in
                guard !items.isEmpty else { return }
                photoSelection = []
                model.importPhotos(items)
            }
            .fullScreenCover(isPresented: pickerBinding(.camera)) {
                CameraPicker { model.importCamera($0) }
                    .ignoresSafeArea()
            }
            .driveHandoff($model.handoff)
    }

    // MARK: Problems

    private var problem: String? {
        model.notice ?? browser.lastError?.reason.message
    }

    private var problemBinding: Binding<Bool> {
        Binding(
            get: { problem != nil },
            set: { shown in
                if !shown {
                    browser.clearError()
                    model.notice = nil
                }
            })
    }

    // MARK: Prompts with a text field or a question

    private var alertBinding: Binding<Bool> {
        Binding(
            get: {
                switch model.prompt {
                case .newFolder, .rename, .deleteForGood, .cellular: true
                case .move, nil: false
                }
            },
            set: { shown in if !shown, !isMoving { model.prompt = nil } })
    }

    private var isMoving: Bool {
        if case .move = model.prompt { return true }
        return false
    }

    private var promptTitle: Text {
        switch model.prompt {
        case .newFolder: Text("New Folder")
        case .rename: Text("Rename")
        case .deleteForGood(_, let label): Text("Delete “\(label)” permanently?")
        case .cellular: Text("Large upload on mobile data")
        case .move, nil: Text(verbatim: "")
        }
    }

    @ViewBuilder
    private func promptActions(_ prompt: DriveScreenModel.Prompt) -> some View {
        switch prompt {
        case .newFolder:
            TextField("Name", text: $promptText)
                .textInputAutocapitalization(.sentences)
                .accessibilityIdentifier("drive-prompt-text")
            Button("Create") { model.createFolder(named: promptText) }
            Button("Cancel", role: .cancel) {}
        case .rename(let row):
            TextField("Name", text: $promptText)
                .accessibilityIdentifier("drive-prompt-text")
            Button("Rename") { model.rename(row, to: promptText) }
            Button("Cancel", role: .cancel) {}
        case .deleteForGood(let ids, _):
            Button("Delete Permanently", role: .destructive) { model.deleteForGood(ids) }
            Button("Cancel", role: .cancel) {}
        case .cellular(let staged, _):
            Button("Upload") { Task { await model.queue(staged) } }
            Button("Cancel", role: .cancel) { model.transfers.discard(staged) }
        case .move:
            EmptyView()
        }
    }

    @ViewBuilder
    private func promptMessage(_ prompt: DriveScreenModel.Prompt) -> some View {
        switch prompt {
        case .deleteForGood: Text("This cannot be undone.")
        case .cellular(_, let bytes):
            Text("You are on a mobile connection and the upload is \(bytes.fileSizeText). It may use a lot of your data plan.")
        default: EmptyView()
        }
    }

    // MARK: Sheets

    private var moveBinding: Binding<Bool> {
        Binding(get: { isMoving }, set: { shown in if !shown, isMoving { model.prompt = nil } })
    }

    private var sharingBinding: Binding<Bool> {
        Binding(get: { model.sharing != nil }, set: { shown in
                if !shown {
                    model.sharing = nil
                    // The row's sharing mark may have changed.
                    Task { await model.browser.reload() }
                }
            })
    }

    private func pickerBinding(_ kind: DriveScreenModel.Picker) -> Binding<Bool> {
        Binding(get: { model.picker == kind }, set: { shown in if !shown, model.picker == kind { model.picker = nil } })
    }
}

// MARK: Hand-over of a downloaded file

/// A file document that writes an existing file, for the export sheet of "Save to Files". The file is read when it is
/// written, not before.
struct DriveFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let url: URL

    init(url: URL) {
        self.url = url
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url)
    }
}

extension View {
    /// "Save to Files" (export sheet) and "Send a Copy" (share sheet) for a file that is ready in the cache.
    func driveHandoff(_ handoff: Binding<DriveHandoff?>) -> some View {
        modifier(DriveHandoffModifier(handoff: handoff))
    }
}

private struct DriveHandoffModifier: ViewModifier {
    @Binding var handoff: DriveHandoff?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .fileExporter(
                isPresented: Binding(
                    get: { handoff?.mode == .save }, set: { shown in if !shown, handoff?.mode == .save { finish() } }),
                document: handoff.map { DriveFileDocument(url: $0.url) }, contentType: .data,
                defaultFilename: handoff?.name
            ) { result in
                if case .failure(let error) = result { failure = error.localizedDescription }
            }
            .sheet(
                isPresented: Binding(
                    get: { handoff?.mode == .send }, set: { shown in if !shown, handoff?.mode == .send { finish() } })
            ) {
                if let handoff {
                    ShareSheet(items: [handoff.url])
                        .presentationDetents([.medium, .large])
                }
            }
            .alert("The file could not be saved", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") {}
            } message: {
                Text(verbatim: failure ?? "")
            }
    }

    /// The sheet is gone: the copy in the cache goes with it.
    private func finish() {
        if let handoff, handoff.isDisposable {
            try? FileManager.default.removeItem(at: handoff.url.deletingLastPathComponent())
        }
        handoff = nil
    }
}

/// The system share sheet for files.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
