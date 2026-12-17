import QuickLook
import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// A step of the iPhone stack below the list of places.
enum DriveRoute: Hashable {
    case place(DriveView)
    case folder(view: DriveView, id: String, name: String)
}

/// The Drive tab (plans/02 I8): a stack on the iPhone (places, folders, then Quick Look), three columns on the iPad
/// (places, files, preview). Only accounts whose key and role allow Drive get this tab.
struct DriveTab: View {
    let session: AccountSession
    @Environment(DriveHub.self) private var hub
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var path: [DriveRoute] = []
    @State private var place: DriveView? = .my
    @State private var previewed: DriveRow?
    @State private var keepsPath = false

    var body: some View {
        let transfers = hub.transfers(for: session)
        Group {
            if sizeClass == .compact {
                stack(transfers)
            } else {
                split(transfers)
            }
        }
        .task(id: router.driveItem) {
            guard let id = router.driveItem else { return }
            router.driveItem = nil
            await open(itemID: id)
        }
    }

    // MARK: Links

    /// `tarlemail://drive/item/<id>`: shows the folder, or the folder of the file and on the iPad the file's preview.
    /// An id that is not in Drive leaves the tab as it is.
    private func open(itemID id: String) async {
        guard let target = await DriveLinkResolver.resolve(id, api: session.services.api.drive) else { return }
        if place != target.view {
            keepsPath = true
            place = target.view
        }
        previewed = nil
        path = target.trail.map { .folder(view: target.view, id: $0.id, name: $0.name) }
        if sizeClass == .compact { path.insert(.place(target.view), at: 0) }
        if let file = target.file, sizeClass != .compact { previewed = DriveRow(entry: file) }
    }

    // MARK: iPhone

    private func stack(_ transfers: DriveTransfers) -> some View {
        NavigationStack(path: $path) {
            DrivePlacesView(session: session, transfers: transfers, selection: nil)
                .navigationDestination(for: DriveRoute.self) { route in
                    screen(route, transfers: transfers, highlightedID: nil, openFile: nil)
                }
        }
        .accessibilityIdentifier("drive")
    }

    // MARK: iPad

    private func split(_ transfers: DriveTransfers) -> some View {
        NavigationSplitView {
            DrivePlacesView(session: session, transfers: transfers, selection: $place)
        } content: {
            if let place {
                NavigationStack(path: $path) {
                    screen(.place(place), transfers: transfers, highlightedID: previewed?.id) { previewed = $0 }
                        .navigationDestination(for: DriveRoute.self) { route in
                            screen(route, transfers: transfers, highlightedID: previewed?.id) { previewed = $0 }
                        }
                }
                .id(place)
            } else {
                EmptyStateView(title: "No place selected", systemImage: "externaldrive", message: "Choose where to look for files.")
            }
        } detail: {
            if let previewed {
                NavigationStack {
                    DrivePreviewPane(transfers: transfers, row: previewed)
                }
                .id(previewed.id)
            } else {
                EmptyStateView(title: "No file selected", systemImage: "doc", message: "Choose a file to preview it.")
            }
        }
        .onChange(of: place) {
            // A link that changed the place has set the path it wants.
            if keepsPath {
                keepsPath = false
                return
            }
            path = []
            previewed = nil
        }
        .accessibilityIdentifier("drive")
    }

    private func screen(
        _ route: DriveRoute, transfers: DriveTransfers, highlightedID: String?, openFile: ((DriveRow) -> Void)?
    ) -> some View {
        let view: DriveView
        var folderID: String?
        var title: String
        switch route {
        case .place(let place):
            view = place
            title = place.titleText
        case .folder(let folderView, let id, let name):
            view = folderView
            folderID = id
            title = name
        }
        return DriveFolderView(
            session: session, transfers: transfers, view: view, folderID: folderID, title: title, highlightedID: highlightedID,
            openFolder: { row in path.append(.folder(view: view, id: row.id, name: row.entry.name)) }, openFile: openFile
        )
        .id(route)
    }
}

/// The places of Drive, with the storage indicator. A list of links on the iPhone, the sidebar on the iPad.
struct DrivePlacesView: View {
    let session: AccountSession
    let transfers: DriveTransfers
    /// The chosen place on the iPad; nil on the iPhone, where a link pushes it.
    let selection: Binding<DriveView?>?
    @State private var storage: DriveBrowserModel

    init(session: AccountSession, transfers: DriveTransfers, selection: Binding<DriveView?>?) {
        self.session = session
        self.transfers = transfers
        self.selection = selection
        _storage = State(initialValue: DriveBrowserModel(session: session, view: .my))
    }

    var body: some View {
        list
            .navigationTitle("Drive")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if storage.state == .loaded || storage.state == .empty { StorageIndicator(browser: storage) }
            }
            .task {
                storage.follow(transfers.uploads)
                await storage.reload()
            }
            .onDisappear { storage.stopFollowing() }
    }

    @ViewBuilder
    private var list: some View {
        if let selection {
            List(selection: selection) {
                ForEach(DriveView.places, id: \.self) { place in
                    Label(place.title, systemImage: place.symbol)
                        .tag(place)
                        .accessibilityIdentifier("drive-place-\(place.rawValue)")
                }
            }
        } else {
            List {
                ForEach(DriveView.places, id: \.self) { place in
                    NavigationLink(value: DriveRoute.place(place)) {
                        Label(place.title, systemImage: place.symbol)
                    }
                    .accessibilityIdentifier("drive-place-\(place.rawValue)")
                }
            }
        }
    }
}

// MARK: Preview column

/// The iPad's detail column: the chosen file in Quick Look, with the ways to take it out of the app.
struct DrivePreviewPane: View {
    let transfers: DriveTransfers
    let row: DriveRow
    @State private var state = PreviewState.loading
    @State private var handoff: DriveHandoff?

    private enum PreviewState: Equatable {
        case loading
        case ready(URL)
        case failed(String)
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                LoadingStateView("Preparing file…")
            case .ready(let url):
                InlineQuickLook(url: url)
                    .ignoresSafeArea(edges: .bottom)
            case .failed(let message):
                ErrorStateView(message: message) { Task { await load() } }
            }
        }
        .navigationTitle(row.entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .ready(let url) = state {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Save to Files", systemImage: "square.and.arrow.down") {
                            handoff = DriveHandoff(url: url, name: row.entry.name, mode: .save, isDisposable: false)
                        }
                        Button("Send a Copy", systemImage: "square.and.arrow.up") {
                            handoff = DriveHandoff(url: url, name: row.entry.name, mode: .send, isDisposable: false)
                        }
                    } label: {
                        Label("Share File", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("drive-preview-share")
                }
            }
        }
        .driveHandoff($handoff)
        .task(id: row.id) { await load() }
        .accessibilityIdentifier("drive-preview-pane")
    }

    private func load() async {
        guard row.allows(.download) else {
            state = .failed(DriveAvailability.reason(for: .download, rows: [row]) ?? "")
            return
        }
        state = .loading
        do {
            state = .ready(try await transfers.fetch(row.entry))
        } catch is CancellationError {
            return
        } catch {
            state = .failed(LoadFailure(error).userMessage)
        }
    }
}

/// `QLPreviewController` inside a view, without its own navigation bar.
private struct InlineQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
