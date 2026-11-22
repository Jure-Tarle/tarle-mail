import SwiftUI
import TMDesign
import TMFeatures

/// Sidebar, message list and reader (plans/01 section 2). The selected folder and the column layout survive a restart
/// through `@SceneStorage`; the window frame is restored by the system.
struct MailWindow: View {
    @State private var model: MailWindowModel
    @SceneStorage("mail.selection") private var storedSelection = ""
    @SceneStorage("mail.columns") private var storedColumns = "all"
    @FocusState private var focus: MailColumn?

    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
        _model = State(initialValue: MailWindowModel(environment: environment))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: columnVisibility) {
            SidebarView(model: model, focus: $focus)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } content: {
            MessageListColumn(model: model, focus: $focus)
                .navigationSplitViewColumnWidth(min: 280, ideal: 360, max: 520)
        } detail: {
            ReaderColumn(model: model, focus: $focus)
        }
        .navigationTitle(model.title)
        .toolbar { MailToolbar(model: model) }
        .focusedSceneValue(model)
        .accessibilityIdentifier("mail.window")
        .task(id: environment.activeSession?.id) {
            model.attach(to: environment.activeSession, restoring: MailSelection(storageKey: storedSelection))
        }
        .onChange(of: model.selection) { _, selection in
            storedSelection = selection?.storageKey ?? ""
        }
        .onChange(of: model.focusRequest) { _, request in
            guard let request else { return }
            focus = request
            model.focusRequest = nil
        }
    }

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { storedColumns == "detail" ? .detailOnly : storedColumns == "double" ? .doubleColumn : .all },
            set: { storedColumns = $0 == .detailOnly ? "detail" : $0 == .doubleColumn ? "double" : "all" })
    }
}

/// The toolbar of plans/01 section 2. The actions arrive with M4 and M5; until then the buttons are disabled.
struct MailToolbar: ToolbarContent {
    let model: MailWindowModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("New Message", systemImage: "square.and.pencil") {}.disabled(true)
            Button("Reply", systemImage: "arrowshape.turn.up.left") {}.disabled(true)
            Button("Reply All", systemImage: "arrowshape.turn.up.left.2") {}.disabled(true)
            Button("Forward", systemImage: "arrowshape.turn.up.right") {}.disabled(true)
            Button("Archive", systemImage: "archivebox") {}.disabled(true)
            Button("Delete", systemImage: "trash") {}.disabled(true)
            Button("Mark as Spam", systemImage: "xmark.bin") {}.disabled(true)
        }
        ToolbarItem(placement: .status) {
            SyncIndicator(session: model.session)
        }
    }
}

private struct SyncIndicator: View {
    let session: AccountSession?

    var body: some View {
        if session?.syncStatus == .syncing {
            ProgressView()
                .controlSize(.small)
                .help("Syncing…")
                .accessibilityLabel("Syncing…")
        }
    }
}
