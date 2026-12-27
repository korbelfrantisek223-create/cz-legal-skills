import SwiftUI

/// Otevřený dokument přes celou obrazovku.
struct EditorScreen: View {
    private let document: DocumentMeta
    private let query: SearchQuery?

    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state: EditorState
    @State private var isShowingPages = false
    @State private var isExporting = false
    @State private var exported: ExportedFile?
    @State private var closingFailed = false

    init(_ request: OpenRequest) {
        var document = request.document
        if let page = request.page, document.pages.indices.contains(page) {
            document.lastPage = page
        }
        self.document = document
        query = request.query
        _state = StateObject(wrappedValue: EditorState(meta: document))
    }

    var body: some View {
        NavigationStack {
            editor
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .overlay {
            if isExporting {
                BusyOverlay(title: "Připravuji PDF…")
            }
        }
        .sheet(isPresented: $isShowingPages, onDismiss: returnToWriting) {
            pagesSheet
        }
        .sheet(item: $exported, onDismiss: returnToWriting) { file in
            ShareSheet(url: file.url)
        }
        .errorAlert($state.errorMessage)
        .alert("Poznámky se nepodařilo uložit", isPresented: $closingFailed) {
            Button("Zkusit znovu") { close() }
            Button("Zavřít i tak", role: .destructive) { forceClose() }
            Button("Zůstat v dokumentu", role: .cancel) {}
        } message: {
            Text("Zkontrolujte, jestli má iPad volné místo. Když dokument zavřete, poslední změny se ztratí.")
        }
        .interactiveDismissDisabled()
    }

    private var editor: some View {
        EditorContainer(document: document, query: query, state: state, store: store)
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .top) {
                if let find = state.find {
                    FindBar(
                        find: find,
                        previous: { state.controller?.showHit(offsetBy: -1) },
                        next: { state.controller?.showHit(offsetBy: 1) },
                        close: { state.controller?.stopFinding() }
                    )
                    .padding(.top, 12)
                }
            }
    }

    // MARK: Lišta

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Hotovo") { close() }
        }
        ToolbarItem(placement: .principal) {
            titleButton
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Zpět", systemImage: "arrow.uturn.backward") {
                state.controller?.undo()
            }
            .disabled(!state.canUndo)
            Button("Znovu", systemImage: "arrow.uturn.forward") {
                state.controller?.redo()
            }
            .disabled(!state.canRedo)
            Button("Exportovat PDF", systemImage: "square.and.arrow.up") {
                export()
            }
            .disabled(isExporting)
        }
    }

    /// Název a číslo strany; klepnutím se otevře přehled stránek.
    private var titleButton: some View {
        Button {
            showPages()
        } label: {
            VStack(spacing: 1) {
                Text(document.name)
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Text("Strana \(state.currentPage + 1) z \(state.pageCount)")
                    .font(.caption)
                    .monospacedDigit()
            }
            .frame(maxWidth: 420)
        }
        .accessibilityHint("Otevře přehled stránek")
    }

    private var pagesSheet: some View {
        PagesSheet(meta: state.controller?.meta ?? document, currentPage: state.currentPage) { page in
            isShowingPages = false
            state.controller?.scrollToPage(page, animated: false)
        }
    }

    // MARK: Akce

    private func showPages() {
        guard saveOrReport() else { return }
        isShowingPages = true
    }

    private func returnToWriting() {
        state.controller?.showTools()
    }

    private func saveOrReport() -> Bool {
        guard let controller = state.controller else { return false }
        if controller.saveEverything() {
            return true
        }
        state.errorMessage = "Poznámky se nepodařilo uložit. Zkontrolujte, jestli má iPad volné místo."
        return false
    }

    private func close() {
        if let controller = state.controller, !controller.saveEverything() {
            closingFailed = true
            return
        }
        forceClose()
    }

    private func forceClose() {
        state.controller?.close()
        dismiss()
    }

    private func export() {
        guard saveOrReport(), let meta = state.controller?.meta else { return }
        isExporting = true
        Task {
            do {
                let url = try await PDFExporter.export(meta)
                isExporting = false
                exported = ExportedFile(url: url)
            } catch {
                isExporting = false
                state.errorMessage = "Export se nepodařil. \(error.localizedDescription)"
            }
        }
    }
}

/// Most mezi SwiftUI a editorem v UIKitu.
private struct EditorContainer: UIViewControllerRepresentable {
    let document: DocumentMeta
    let query: SearchQuery?
    let state: EditorState
    let store: LibraryStore

    func makeUIViewController(context: Context) -> EditorViewController {
        let store = self.store
        let controller = EditorViewController(meta: document, state: state) { meta in
            try store.save(meta)
        }
        state.controller = controller
        if let query {
            controller.startFinding(query)
        }
        return controller
    }

    func updateUIViewController(_ controller: EditorViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: EditorViewController, coordinator: ()) {
        controller.close()
    }
}

/// Přehled stránek pro rychlý skok.
private struct PagesSheet: View {
    let meta: DocumentMeta
    let currentPage: Int
    let select: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 20)]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    grid
                }
                .onAppear {
                    proxy.scrollTo(currentPage, anchor: .center)
                }
            }
            .navigationTitle("Stránky")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zavřít") { dismiss() }
                }
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 22) {
            ForEach(meta.pages.indices, id: \.self) { page in
                PageCell(meta: meta, page: page, isCurrent: page == currentPage) {
                    select(page)
                }
                .id(page)
            }
        }
        .padding(24)
    }
}

private struct PageCell: View {
    let meta: DocumentMeta
    let page: Int
    let isCurrent: Bool
    let action: () -> Void

    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                PagePreview(image: image)
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(.tint, lineWidth: 3)
                        }
                    }
                Text("\(page + 1)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Strana \(page + 1)")
        .task {
            if image == nil {
                image = await ThumbnailWorker.shared.page(page, of: meta, width: 320)
            }
        }
    }
}
