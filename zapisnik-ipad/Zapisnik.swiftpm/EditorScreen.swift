import SwiftUI

/// Otevřené dokumenty přes celou obrazovku, jeden nebo dva vedle sebe.
struct EditorScreen: View {
    private enum Sheet: Identifiable {
        case pages(Pane)
        /// Výběr dokumentu do druhého okna, nebo místo toho, co je v daném okně.
        case picker(replacing: Pane?)

        var id: String {
            switch self {
            case .pages(let pane): return "stranky-\(pane.id)"
            case .picker(let pane): return "vyber-\(pane?.id.uuidString ?? "nove")"
            }
        }
    }

    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var workspace: Workspace
    /// Jak velkou část zabírá první okno.
    @AppStorage("pomerOken") private var ratio = 0.5
    @State private var sheet: Sheet?
    @State private var isExporting = false
    @State private var exported: ExportedFile?
    /// Zavření, které čeká, protože se poznámky nepovedlo uložit.
    @State private var failedClosing: FailedClosing?

    private struct FailedClosing {
        let retry: () -> Void
        let force: () -> Void
    }

    init(_ request: OpenRequest) {
        _workspace = StateObject(wrappedValue: Workspace(request))
    }

    var body: some View {
        NavigationStack {
            windows
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .overlay {
            if isExporting {
                BusyOverlay(title: "Připravuji PDF…")
            }
        }
        .sheet(item: $sheet, onDismiss: workspace.returnToWriting) { sheet in
            content(of: sheet)
        }
        .sheet(item: $exported, onDismiss: workspace.returnToWriting) { file in
            ShareSheet(url: file.url)
        }
        .alert("Poznámky se nepodařilo uložit", isPresented: isClosingFailed, presenting: failedClosing) { closing in
            Button("Zkusit znovu") { closing.retry() }
            Button("Zavřít i tak", role: .destructive) { closing.force() }
            Button("Zůstat v dokumentu", role: .cancel) {}
        } message: { _ in
            Text("Zkontrolujte, jestli má iPad volné místo. Když dokument zavřete, poslední změny se ztratí.")
        }
        .interactiveDismissDisabled()
        .onChange(of: sheet?.id) { _, shown in
            if shown != nil { workspace.pauseWriting() }
        }
        .onChange(of: exported?.id) { _, shown in
            if shown != nil { workspace.pauseWriting() }
        }
    }

    private var isClosingFailed: Binding<Bool> {
        Binding(
            get: { failedClosing != nil },
            set: { shown in
                if !shown { failedClosing = nil }
            }
        )
    }

    // MARK: Okna

    private var isSplit: Bool {
        workspace.panes.count > 1
    }

    private var windows: some View {
        GeometryReader { proxy in
            let layout = SplitLayout(size: proxy.size, ratio: ratio, isSplit: isSplit)
            ZStack(alignment: .topLeading) {
                ForEach(workspace.panes) { pane in
                    let frame = layout.frame(at: workspace.panes.firstIndex { $0 === pane } ?? 0)
                    PaneView(
                        pane: pane,
                        toolPicker: workspace.toolPicker,
                        store: store,
                        isActive: pane === workspace.active,
                        header: isSplit ? header(for: pane) : nil
                    )
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                }
                if isSplit {
                    SplitHandle(layout: layout, ratio: $ratio)
                }
            }
            .coordinateSpace(name: SplitHandle.space)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard)
    }

    private func header(for pane: Pane) -> PaneHeader.Actions {
        PaneHeader.Actions(
            showPages: { showPages(of: pane) },
            replace: { sheet = .picker(replacing: pane) },
            swap: { workspace.swapPanes() },
            export: { export(pane) },
            close: { close(pane) }
        )
    }

    // MARK: Lišta

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Hotovo") { closeAll() }
        }
        ToolbarItem(placement: .principal) {
            if !isSplit {
                TitleButton(pane: workspace.active, state: workspace.active.state) {
                    showPages(of: workspace.active)
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            StepButton(kind: .undo, state: workspace.active.state)
        }
        ToolbarItem(placement: .topBarTrailing) {
            StepButton(kind: .redo, state: workspace.active.state)
        }
        if !isSplit {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Dvě okna", systemImage: "rectangle.split.2x1") {
                    sheet = .picker(replacing: nil)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Exportovat PDF", systemImage: "square.and.arrow.up") {
                    export(workspace.active)
                }
                .disabled(isExporting)
            }
        }
    }

    // MARK: Listy

    @ViewBuilder
    private func content(of sheet: Sheet) -> some View {
        switch sheet {
        case .pages(let pane):
            PagesSheet(meta: pane.meta, currentPage: pane.state.currentPage) { page in
                self.sheet = nil
                pane.state.controller?.scrollToPage(page, animated: false)
            }
        case .picker(let replaced):
            DocumentPicker(
                excluded: Set(workspace.panes.map(\.document.id)),
                neighbour: (replaced.flatMap(workspace.neighbour) ?? workspace.active).document
            ) { document in
                self.sheet = nil
                open(document, replacing: replaced)
            }
        }
    }

    // MARK: Akce

    private func open(_ document: DocumentMeta, replacing pane: Pane?) {
        let request = OpenRequest(document: document)
        guard let pane else {
            workspace.openBeside(request)
            return
        }
        whenSaved([pane]) {
            workspace.replace(pane, with: request)
        }
    }

    private func showPages(of pane: Pane) {
        guard saveOrReport(pane) else { return }
        sheet = .pages(pane)
    }

    private func saveOrReport(_ pane: Pane) -> Bool {
        guard let controller = pane.state.controller else { return false }
        if controller.saveEverything() {
            return true
        }
        pane.state.errorMessage = "Poznámky se nepodařilo uložit. Zkontrolujte, jestli má iPad volné místo."
        return false
    }

    /// Okno se zavře, až když je všechno uložené, nebo když to uživatel potvrdí.
    private func whenSaved(_ panes: [Pane], _ action: @escaping () -> Void) {
        let saved = panes.map { $0.state.controller?.saveEverything() ?? true }
        guard saved.allSatisfy({ $0 }) else {
            failedClosing = FailedClosing(
                // Až po zavření dotazu, jinak by se nový hned zase schoval.
                retry: { DispatchQueue.main.async { whenSaved(panes, action) } },
                force: action
            )
            return
        }
        action()
    }

    private func close(_ pane: Pane) {
        whenSaved([pane]) {
            workspace.close(pane)
        }
    }

    private func closeAll() {
        whenSaved(workspace.panes) {
            for pane in workspace.panes {
                pane.state.controller?.close()
            }
            dismiss()
        }
    }

    private func export(_ pane: Pane) {
        guard !isExporting, saveOrReport(pane) else { return }
        isExporting = true
        Task {
            do {
                let url = try await PDFExporter.export(pane.meta)
                isExporting = false
                exported = ExportedFile(url: url)
            } catch {
                isExporting = false
                pane.state.errorMessage = "Export se nepodařil. \(error.localizedDescription)"
            }
        }
    }
}

/// Název a číslo strany; klepnutím se otevře přehled stránek.
private struct TitleButton: View {
    let pane: Pane
    @ObservedObject var state: EditorState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(pane.document.name)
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
}

/// Zpět a Znovu pro okno, ve kterém se naposledy pracovalo.
private struct StepButton: View {
    enum Kind {
        case undo
        case redo
    }

    let kind: Kind
    @ObservedObject var state: EditorState

    var body: some View {
        switch kind {
        case .undo:
            Button("Zpět", systemImage: "arrow.uturn.backward") {
                state.controller?.undo()
            }
            .disabled(!state.canUndo)
        case .redo:
            Button("Znovu", systemImage: "arrow.uturn.forward") {
                state.controller?.redo()
            }
            .disabled(!state.canRedo)
        }
    }
}
