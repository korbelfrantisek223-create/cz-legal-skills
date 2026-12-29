import PencilKit
import SwiftUI

/// Jedno okno editoru.
@MainActor
final class Pane: ObservableObject, Identifiable {
    let id = UUID()
    let document: DocumentMeta
    let query: SearchQuery?
    let state: EditorState

    init(_ request: OpenRequest) {
        var document = request.document
        if let page = request.page, document.pages.indices.contains(page) {
            document.lastPage = page
        }
        self.document = document
        query = request.query
        state = EditorState(meta: document)
    }

    /// Současná podoba dokumentu, třeba i s přidanými stránkami.
    var meta: DocumentMeta {
        state.controller?.meta ?? document
    }
}

/// Otevřená okna. Vždy aspoň jedno, nejvýš dvě a nikdy dvakrát stejný dokument:
/// dvě okna by si jinak navzájem přepisovala poznámky.
@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var panes: [Pane] = []
    /// Okno, ve kterém se naposledy pracovalo.
    @Published private(set) var active: Pane

    let toolPicker = EditorViewController.makeToolPicker()

    init(_ request: OpenRequest) {
        let pane = Pane(request)
        active = pane
        panes = [pane]
        connect(pane)
    }

    func neighbour(of pane: Pane) -> Pane? {
        panes.first { $0 !== pane }
    }

    func openBeside(_ request: OpenRequest) {
        guard panes.count == 1, !isOpen(request.document) else { return }
        let pane = Pane(request)
        connect(pane)
        panes.append(pane)
        active = pane
    }

    func replace(_ pane: Pane, with request: OpenRequest) {
        guard let index = panes.firstIndex(where: { $0 === pane }), !isOpen(request.document) else { return }
        let new = Pane(request)
        connect(new)
        disconnect(pane)
        panes[index] = new
        active = new
    }

    func close(_ pane: Pane) {
        guard let other = neighbour(of: pane) else { return }
        disconnect(pane)
        panes = [other]
        active = other
        // Až zavřené okno zmizí, paletka se vrátí k tomu, co zbylo.
        DispatchQueue.main.async {
            other.state.controller?.showTools()
        }
    }

    func swapPanes() {
        panes.reverse()
    }

    /// Před otevřením listu.
    func pauseWriting() {
        for pane in panes {
            pane.state.controller?.hideTools()
        }
    }

    /// Po zavření listu nebo dialogu.
    func returnToWriting() {
        active.state.controller?.showTools()
    }

    private func isOpen(_ document: DocumentMeta) -> Bool {
        panes.contains { $0.document.id == document.id }
    }

    private func connect(_ pane: Pane) {
        pane.state.onActivity = { [weak self, weak pane] in
            guard let self, let pane, self.active !== pane else { return }
            self.active = pane
        }
        pane.state.onWriting = { [weak self, weak pane] isWriting in
            guard let self, let pane else { return }
            self.neighbour(of: pane)?.state.controller?.setNeighbourWriting(isWriting)
        }
    }

    private func disconnect(_ pane: Pane) {
        pane.state.controller?.close()
        pane.state.onActivity = nil
        pane.state.onWriting = nil
    }
}

/// Rozložení jednoho nebo dvou oken. Naležato leží vedle sebe, nastojato nad sebou.
struct SplitLayout: Equatable {
    static let gap: CGFloat = 12
    static let range: ClosedRange<Double> = 0.25...0.75

    let size: CGSize
    let ratio: Double
    let isSplit: Bool

    var isSideBySide: Bool {
        size.width > size.height
    }

    private var available: CGFloat {
        max(0, (isSideBySide ? size.width : size.height) - SplitLayout.gap)
    }

    /// Délka prvního okna ve směru dělení.
    private var first: CGFloat {
        let share = min(max(ratio, SplitLayout.range.lowerBound), SplitLayout.range.upperBound)
        return (available * CGFloat(share)).rounded()
    }

    func frame(at index: Int) -> CGRect {
        guard isSplit else { return CGRect(origin: .zero, size: size) }
        let start = index == 0 ? 0 : first + SplitLayout.gap
        let length = index == 0 ? first : available - first
        return isSideBySide
            ? CGRect(x: start, y: 0, width: length, height: size.height)
            : CGRect(x: 0, y: start, width: size.width, height: length)
    }

    var divider: CGRect {
        isSideBySide
            ? CGRect(x: first, y: 0, width: SplitLayout.gap, height: size.height)
            : CGRect(x: 0, y: first, width: size.width, height: SplitLayout.gap)
    }

    /// Poměr, při kterém je předěl pod prstem. Uprostřed se přichytí.
    func ratio(at point: CGPoint) -> Double {
        guard available > 0 else { return 0.5 }
        let position = (isSideBySide ? point.x : point.y) - SplitLayout.gap / 2
        let share = Double(position / available)
        if abs(share - 0.5) < 0.02 { return 0.5 }
        return min(max(share, SplitLayout.range.lowerBound), SplitLayout.range.upperBound)
    }
}

/// Předěl mezi okny, posouvá se prstem.
struct SplitHandle: View {
    static let space = "okna"

    let layout: SplitLayout
    @Binding var ratio: Double

    var body: some View {
        let frame = layout.divider
        ZStack {
            Color(uiColor: .systemBackground)
            Capsule()
                .fill(Color(uiColor: .tertiaryLabel))
                .frame(width: layout.isSideBySide ? 5 : 48, height: layout.isSideBySide ? 48 : 5)
        }
        .frame(width: frame.width, height: frame.height)
        // Uchopit jde i kousek vedle.
        .contentShape(Rectangle().inset(by: -10))
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named(SplitHandle.space))
                .onChanged { ratio = layout.ratio(at: $0.location) }
        )
        .offset(x: frame.minX, y: frame.minY)
        .accessibilityElement()
        .accessibilityLabel("Předěl oken")
        .accessibilityValue("\(Int((ratio * 100).rounded())) %")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.1 : -0.1
            ratio = min(max(ratio + step, SplitLayout.range.lowerBound), SplitLayout.range.upperBound)
        }
    }
}
