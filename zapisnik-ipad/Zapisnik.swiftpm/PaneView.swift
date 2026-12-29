import PencilKit
import SwiftUI

/// Obsah jednoho okna: dokument, nálezy hledání a při dvou oknech i záhlaví.
struct PaneView: View {
    let pane: Pane
    @ObservedObject private var state: EditorState
    let toolPicker: PKToolPicker
    let store: LibraryStore
    let isActive: Bool
    let header: PaneHeader.Actions?

    init(pane: Pane, toolPicker: PKToolPicker, store: LibraryStore, isActive: Bool, header: PaneHeader.Actions?) {
        self.pane = pane
        state = pane.state
        self.toolPicker = toolPicker
        self.store = store
        self.isActive = isActive
        self.header = header
    }

    var body: some View {
        VStack(spacing: 0) {
            if let header {
                PaneHeader(name: pane.document.name, state: state, isActive: isActive, actions: header)
            }
            EditorContainer(pane: pane, toolPicker: toolPicker, store: store)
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
        .errorAlert($state.errorMessage)
    }
}

/// Záhlaví okna, když jsou otevřená dvě.
struct PaneHeader: View {
    struct Actions {
        let showPages: () -> Void
        let replace: () -> Void
        let swap: () -> Void
        let export: () -> Void
        let close: () -> Void
    }

    let name: String
    @ObservedObject var state: EditorState
    let isActive: Bool
    let actions: Actions

    var body: some View {
        HStack(spacing: 0) {
            button("Zavřít okno", "xmark", actions.close)
            Button(action: actions.showPages) {
                VStack(spacing: 0) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    Text("Strana \(state.currentPage + 1) z \(state.pageCount)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Otevře přehled stránek")
            Menu {
                Button("Jiný dokument", systemImage: "doc.on.doc", action: actions.replace)
                Button("Prohodit okna", systemImage: "arrow.left.arrow.right", action: actions.swap)
                Button("Exportovat PDF", systemImage: "square.and.arrow.up", action: actions.export)
            } label: {
                icon("ellipsis")
            }
            .accessibilityLabel("Možnosti okna")
        }
        .frame(height: 44)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func button(_ title: String, _ systemImage: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon(systemImage)
        }
        .accessibilityLabel(title)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .frame(width: 48, height: 44)
            .contentShape(Rectangle())
    }
}

/// Most mezi SwiftUI a editorem v UIKitu.
private struct EditorContainer: UIViewControllerRepresentable {
    let pane: Pane
    let toolPicker: PKToolPicker
    let store: LibraryStore

    func makeUIViewController(context: Context) -> EditorViewController {
        let store = self.store
        let controller = EditorViewController(
            meta: pane.document,
            state: pane.state,
            toolPicker: toolPicker
        ) { meta in
            try store.save(meta)
        }
        pane.state.controller = controller
        if let query = pane.query {
            controller.startFinding(query)
        }
        return controller
    }

    func updateUIViewController(_ controller: EditorViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: EditorViewController, coordinator: ()) {
        controller.close()
    }
}
