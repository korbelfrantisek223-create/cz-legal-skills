import UIKit
import Combine
import PencilKit

/// Hledaný text a pozice mezi nálezy v otevřeném dokumentu.
struct FindState: Equatable {
    let text: String
    /// Než se nálezy spočítají, je prázdný.
    var index: Int?
    var total = 0
}

/// Stav editoru pro lištu ve SwiftUI.
@MainActor
final class EditorState: ObservableObject {
    @Published var currentPage: Int
    @Published var pageCount: Int
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var errorMessage: String?
    @Published var find: FindState?
    weak var controller: EditorViewController?
    /// Uživatel v tomhle okně začal psát nebo posouvat.
    var onActivity: (() -> Void)?
    /// Začátek a konec tahu, aby se mezitím nehýbalo druhé okno.
    var onWriting: ((Bool) -> Void)?

    init(meta: DocumentMeta) {
        pageCount = meta.pages.count
        currentPage = min(max(meta.lastPage, 0), max(meta.pages.count - 1, 0))
    }
}

/// Jeden krok Zpět: jak stránka vypadala předtím.
private final class UndoStep: NSObject {
    let page: Int
    let drawing: PKDrawing

    init(page: Int, drawing: PKDrawing) {
        self.page = page
        self.drawing = drawing
        super.init()
    }
}

/// Souvislé rolování stránkami. Posun a zoom dělá jeden UIScrollView (jen prst),
/// píše se do pláten jednotlivých stránek (jen Apple Pencil). V paměti jsou
/// pouze stránky poblíž obrazovky.
final class EditorViewController: UIViewController, UIScrollViewDelegate, PageViewOwner {
    private enum Metrics {
        static let margin: CGFloat = 14
        static let gap: CGFloat = 16
        static let footer: CGFloat = 130
        /// Místo pod poslední stránkou, aby ji nezakryla paletka nástrojů.
        static let bottomInset: CGFloat = 110
        static let maxInkPixels: CGFloat = 16_000_000
        static let maxImagePixels: CGFloat = 12_000_000
    }

    private(set) var meta: DocumentMeta
    private let state: EditorState
    private let saveMeta: (DocumentMeta) throws -> Void

    private let ink: InkStore
    private let renderer: PageRenderer
    private let toolPicker: PKToolPicker
    private let steps = UndoManager()

    private let scroller = UIScrollView()
    private let content = UIView()
    private let addPageButton = UIButton(type: .system)

    private var frames: [CGRect] = []
    private var contentSize: CGSize = .zero
    private var live: [Int: PageView] = [:]
    private var pool: [PageView] = []
    private let imageCache = NSCache<NSString, UIImage>()

    private var laidOutSize: CGSize = .zero
    private var isRelayouting = false
    private var fitZoom: CGFloat = 1
    /// Bod dokumentu uprostřed horního okraje obrazovky; drží místo při otočení.
    private var anchor: CGPoint = .zero

    private var visiblePage: Int
    private var writingPage: PageView?
    private var toolSession = 0
    private var lastErase: (page: Int, session: Int)?
    private var reportedMissingPDF = false
    private var hits: [PlacedHit] = []
    private var currentHit = 0
    private var finding: Task<Void, Never>?
    private var isClosed = false
    private var isNeighbourWriting = false

    // MARK: Životní cyklus

    /// Paletka je pro obě okna společná, takže v obou píše stejný nástroj.
    init(
        meta: DocumentMeta,
        state: EditorState,
        toolPicker: PKToolPicker,
        saveMeta: @escaping (DocumentMeta) throws -> Void
    ) {
        self.meta = meta
        self.state = state
        self.toolPicker = toolPicker
        self.saveMeta = saveMeta
        visiblePage = state.currentPage
        ink = InkStore(documentID: meta.id)
        renderer = PageRenderer(documentID: meta.id)
        super.init(nibName: nil, bundle: nil)
        steps.levelsOfUndo = 200
        imageCache.totalCostLimit = 200_000_000
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) se nepoužívá")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        view.clipsToBounds = true
        ink.onError = { [weak self] message in
            self?.report(message)
        }

        scroller.delegate = self
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.delaysContentTouches = false
        scroller.bouncesZoom = false
        scroller.alwaysBounceVertical = true
        scroller.showsHorizontalScrollIndicator = false
        view.addSubview(scroller)
        scroller.addSubview(content)

        var configuration = UIButton.Configuration.gray()
        configuration.title = "Přidat stránku"
        configuration.image = UIImage(systemName: "plus")
        configuration.imagePadding = 8
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 24, bottom: 14, trailing: 24)
        addPageButton.configuration = configuration
        addPageButton.addTarget(self, action: #selector(addPage), for: .touchUpInside)
        addPageButton.isHidden = meta.kind != .notebook
        content.addSubview(addPageButton)

        computeFrames()
        observeAppLifecycle()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showTools()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        saveEverything()
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    /// Sem míří i tlačítka Zpět a Znovu na paletce nástrojů.
    override var undoManager: UndoManager? {
        steps
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        imageCache.removeAllObjects()
        for pageView in pool {
            detachFromTools(pageView)
        }
        pool.removeAll()
    }

    private func observeAppLifecycle() {
        let names: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification,
            UIScene.willDeactivateNotification
        ]
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(appIsLeaving), name: name, object: nil)
        }
    }

    @objc private func appIsLeaving() {
        saveEverything()
    }

    // MARK: Ukládání

    /// Uloží rukopis i poslední stránku a počká na dokončení.
    @discardableResult
    func saveEverything() -> Bool {
        guard !isClosed else { return true }
        for pageView in live.values {
            capture(pageView)
        }
        var succeeded = ink.flush()

        var updated = meta
        updated.lastPage = visiblePage
        updated.openedAt = Date()
        if ink.hasChanges {
            updated.modifiedAt = Date()
        }
        do {
            try saveMeta(updated)
            meta = updated
        } catch {
            succeeded = false
        }
        return succeeded
    }

    /// Převezme z plátna i tah, o kterém ještě nepřišlo oznámení.
    private func capture(_ pageView: PageView) {
        guard pageView.wasTouched, pageView.pageIndex >= 0 else { return }
        let page = pageView.pageIndex
        let current = pageView.canvas.drawing
        if current.strokes.count != ink.drawing(at: page).strokes.count {
            ink.set(current, at: page)
        }
    }

    /// Volá se při zavření editoru, až když je vše uložené.
    func close() {
        guard !isClosed else { return }
        if writingPage != nil {
            endWriting()
        }
        saveEverything()
        isClosed = true
        NotificationCenter.default.removeObserver(self)
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        renderer.cancelAll()
        finding?.cancel()
        steps.removeAllActions()
        for pageView in Array(live.values) + pool {
            detachFromTools(pageView)
        }
        toolPicker.setVisible(false, forFirstResponder: self)
        resignFirstResponder()
    }

    private func report(_ message: String) {
        // Až po dokončení právě probíhajícího překreslení SwiftUI.
        DispatchQueue.main.async { [weak self] in
            self?.state.errorMessage = message
        }
    }

    // MARK: Nástroje

    static func makeToolPicker() -> PKToolPicker {
        let picker = systemToolPicker()
        picker.colorUserInterfaceStyle = .light
        picker.showsDrawingPolicyControls = false
        picker.stateAutosaveName = "zapisnik.nastroje"
        return picker
    }

    private static func systemToolPicker() -> PKToolPicker {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) {
            // Jen to, co je na poznámky potřeba.
            let blue = UIColor(red: 0.05, green: 0.28, blue: 0.75, alpha: 1)
            let yellow = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1)
            let green = UIColor(red: 0.35, green: 0.85, blue: 0.35, alpha: 1)
            let items: [PKToolPickerItem] = [
                PKToolPickerInkingItem(type: .pen, color: .black, width: 3.0, identifier: "zapisnik.pero.cerne"),
                PKToolPickerInkingItem(type: .pen, color: blue, width: 3.0, identifier: "zapisnik.pero.modre"),
                PKToolPickerInkingItem(type: .marker, color: yellow, width: 20.0, identifier: "zapisnik.zvyraznovac.zluty"),
                PKToolPickerInkingItem(type: .marker, color: green, width: 20.0, identifier: "zapisnik.zvyraznovac.zeleny"),
                PKToolPickerEraserItem(type: .vector),
                PKToolPickerLassoItem()
            ]
            return PKToolPicker(toolItems: items)
        }
        #endif
        return PKToolPicker()
    }

    /// Paletka patří editoru jako celku, takže nemizí při přechodu mezi stránkami.
    func showTools() {
        guard !isClosed, viewIfLoaded?.window != nil else { return }
        setToolsVisible(true)
        becomeFirstResponder()
    }

    /// Schová paletku, aby nepřekážela v listech nad editorem.
    func hideTools() {
        setToolsVisible(false)
    }

    private func setToolsVisible(_ visible: Bool) {
        toolPicker.setVisible(visible, forFirstResponder: self)
        for pageView in Array(live.values) + pool {
            toolPicker.setVisible(visible, forFirstResponder: pageView.canvas)
        }
    }

    private func attachToTools(_ pageView: PageView) {
        toolPicker.addObserver(pageView.canvas)
        toolPicker.setVisible(true, forFirstResponder: pageView.canvas)
        pageView.canvas.tool = toolPicker.selectedTool
    }

    private func detachFromTools(_ pageView: PageView) {
        toolPicker.removeObserver(pageView.canvas)
        toolPicker.setVisible(false, forFirstResponder: pageView.canvas)
    }

    // MARK: Rozložení stránek (v jednotkách rukopisu)

    private func computeFrames() {
        var y = Metrics.margin
        frames = meta.pages.map { page in
            let frame = CGRect(origin: CGPoint(x: Metrics.margin, y: y), size: page.inkSize)
            y = frame.maxY + Metrics.gap
            return frame
        }
        let width = InkSpace.pageWidth + 2 * Metrics.margin
        if meta.kind == .notebook {
            addPageButton.bounds = CGRect(x: 0, y: 0, width: 240, height: 52)
            addPageButton.center = CGPoint(x: width / 2, y: y + Metrics.footer / 2 - Metrics.gap / 2)
            y += Metrics.footer
        }
        contentSize = CGSize(width: width, height: y)
    }

    private func applyContentSize() {
        let zoom = scroller.zoomScale
        content.bounds = CGRect(origin: .zero, size: contentSize)
        content.center = CGPoint(x: contentSize.width * zoom / 2, y: contentSize.height * zoom / 2)
        scroller.contentSize = CGSize(width: contentSize.width * zoom, height: contentSize.height * zoom)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0, size != laidOutSize else { return }
        relayout(for: size)
    }

    private func relayout(for size: CGSize) {
        let isFirst = laidOutSize == .zero
        let wasFitted = isFirst || abs(scroller.zoomScale - fitZoom) < 0.02
        let savedAnchor = anchor

        isRelayouting = true
        laidOutSize = size
        applyContentSize()
        scroller.frame = CGRect(origin: .zero, size: size)
        fitZoom = size.width / contentSize.width

        let tallest = meta.pages.map(\.inkSize.height).max() ?? InkSpace.pageWidth
        let wholePage = size.height / (tallest + 2 * Metrics.margin)
        let minimum = min(fitZoom, max(wholePage, fitZoom * 0.4))
        let maximum = max(4, fitZoom * 3)
        let zoom = wasFitted ? fitZoom : min(max(scroller.zoomScale, minimum), maximum)

        scroller.minimumZoomScale = min(minimum, scroller.zoomScale)
        scroller.maximumZoomScale = max(maximum, scroller.zoomScale)
        scroller.zoomScale = zoom
        scroller.minimumZoomScale = minimum
        scroller.maximumZoomScale = maximum
        applyContentSize()
        updateInsets()
        allowOnlyFingersToScroll()

        if isFirst {
            let page = min(max(meta.lastPage, 0), frames.count - 1)
            scroller.contentOffset = offset(showingTopOf: page)
        } else {
            let target = CGPoint(x: savedAnchor.x * zoom - size.width / 2, y: savedAnchor.y * zoom)
            scroller.contentOffset = clamped(target)
        }
        isRelayouting = false
        viewportChanged()
        if isFirst {
            revealCurrentHit()
        }
    }

    /// Posouvá a přibližuje jen prst (nebo trackpad), nikdy Apple Pencil.
    private func allowOnlyFingersToScroll() {
        let fingers = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        scroller.panGestureRecognizer.allowedTouchTypes = fingers
        scroller.pinchGestureRecognizer?.allowedTouchTypes = fingers
    }

    /// Dokument užší než obrazovka zůstává uprostřed.
    private func updateInsets() {
        let side = max(0, (scroller.bounds.width - scroller.contentSize.width) / 2)
        let insets = UIEdgeInsets(top: 0, left: side, bottom: Metrics.bottomInset, right: side)
        if scroller.contentInset != insets {
            scroller.contentInset = insets
        }
    }

    private func clamped(_ offset: CGPoint) -> CGPoint {
        let inset = scroller.contentInset
        let maxX = max(-inset.left, scroller.contentSize.width + inset.right - scroller.bounds.width)
        let maxY = max(-inset.top, scroller.contentSize.height + inset.bottom - scroller.bounds.height)
        return CGPoint(
            x: min(max(offset.x, -inset.left), maxX),
            y: min(max(offset.y, -inset.top), maxY)
        )
    }

    private func offset(showingTopOf page: Int) -> CGPoint {
        let y = (frames[page].minY - Metrics.margin) * scroller.zoomScale
        return clamped(CGPoint(x: scroller.contentOffset.x, y: y))
    }

    /// Co je právě vidět, v souřadnicích dokumentu.
    private var visibleRect: CGRect {
        let zoom = scroller.zoomScale
        let bounds = scroller.bounds
        return CGRect(
            x: bounds.minX / zoom,
            y: bounds.minY / zoom,
            width: bounds.width / zoom,
            height: bounds.height / zoom
        )
    }

    func scrollToPage(_ page: Int, animated: Bool) {
        guard frames.indices.contains(page), laidOutSize != .zero else { return }
        scroller.setContentOffset(offset(showingTopOf: page), animated: animated)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        content
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !isRelayouting else { return }
        updateInsets()
        viewportChanged()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isRelayouting else { return }
        viewportChanged()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        activate()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        activate()
    }

    /// Od teď sem míří Zpět a Znovu.
    private func activate() {
        state.onActivity?()
        if !isClosed, !isFirstResponder, !live.values.contains(where: { $0.canvas.isFirstResponder }) {
            becomeFirstResponder()
        }
    }

    private func viewportChanged() {
        guard laidOutSize != .zero, !frames.isEmpty else { return }
        let visible = visibleRect
        anchor = CGPoint(x: visible.midX, y: visible.minY)
        updateLivePages(visible)
        updateCurrentPage(visible)
        scheduleSharpening()
    }

    private func updateCurrentPage(_ visible: CGRect) {
        let middle = visible.midY
        let page = frames.firstIndex { $0.maxY + Metrics.gap / 2 >= middle } ?? frames.count - 1
        guard page != visiblePage else { return }
        visiblePage = page
        // Ne uprostřed vykreslování SwiftUI (např. při otočení iPadu).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state.currentPage = self.visiblePage
        }
    }

    // MARK: Stránky v paměti

    private func updateLivePages(_ visible: CGRect) {
        let near = visible.insetBy(dx: 0, dy: -0.6 * visible.height)
        let far = visible.insetBy(dx: 0, dy: -1.4 * visible.height)
        for (page, pageView) in live where pageView !== writingPage {
            let frame = frames[page]
            if frame.maxY < far.minY || frame.minY > far.maxY {
                unload(page, pageView)
            }
        }
        for page in frames.indices where live[page] == nil {
            let frame = frames[page]
            if frame.minY > near.maxY { break }
            if frame.maxY >= near.minY {
                loadPage(page)
            }
        }
    }

    private func loadPage(_ page: Int) {
        let pageView: PageView
        if let recycled = pool.popLast() {
            pageView = recycled
        } else {
            pageView = PageView(frame: frames[page])
            pageView.owner = self
            attachToTools(pageView)
        }
        pageView.configure(
            page: page,
            frame: frames[page],
            drawing: ink.drawing(at: page),
            inkScale: restingInkScale(for: page)
        )
        live[page] = pageView
        content.addSubview(pageView)
        showHits(on: pageView)
        requestBase(for: pageView)
    }

    private func unload(_ page: Int, _ pageView: PageView) {
        capture(pageView)
        live[page] = nil
        if pageView.canvas.isFirstResponder {
            becomeFirstResponder()
        }
        pageView.removeFromSuperview()
        pageView.prepareForReuse()
        ink.release(page: page)
        // Popsané plátno se pro jinou stránku nepoužije, viz replaceCanvas.
        if pool.count < 3, !pageView.isCanvasUsed {
            pool.append(pageView)
        } else {
            detachFromTools(pageView)
        }
    }

    // MARK: Ostrost

    private var screenScale: CGFloat {
        let scale = traitCollection.displayScale
        return scale > 0 ? scale : 2
    }

    private func restingInkScale(for page: Int) -> CGFloat {
        min(max(fitZoom, 0.5), maxInkScale(for: page))
    }

    /// Strop, aby plátno při velkém přiblížení nezabralo příliš paměti.
    private func maxInkScale(for page: Int) -> CGFloat {
        let size = frames[page].size
        return (Metrics.maxInkPixels / (size.width * size.height)).squareRoot() / screenScale
    }

    private func baseDensity(for page: Int) -> CGFloat {
        let size = frames[page].size
        let limit = (Metrics.maxImagePixels / (size.width * size.height)).squareRoot()
        return min(fitZoom * screenScale, limit)
    }

    private func requestBase(for pageView: PageView) {
        let page = pageView.pageIndex
        let density = baseDensity(for: page)
        guard abs(pageView.requestedBaseDensity - density) > 0.01 else { return }
        pageView.requestedBaseDensity = density
        pageView.baseOperation?.cancel()

        let key = "\(page)@\(Int(density * 100))" as NSString
        if let image = imageCache.object(forKey: key) {
            pageView.showBase(image)
            return
        }
        let region = CGRect(origin: .zero, size: frames[page].size)
        pageView.baseOperation = renderer.render(
            meta, page: page, region: region, density: density, urgent: false
        ) { [weak self, weak pageView] image in
            guard let self, let pageView, pageView.pageIndex == page else { return }
            guard let image else {
                self.reportMissingPDF()
                return
            }
            let cost = Int(region.width * region.height * density * density * 4)
            self.imageCache.setObject(image, forKey: key, cost: cost)
            pageView.showBase(image)
        }
    }

    private func reportMissingPDF() {
        guard !reportedMissingPDF else { return }
        reportedMissingPDF = true
        report("Původní PDF se nepodařilo otevřít. Vaše poznámky zůstávají uložené.")
    }

    private func scheduleSharpening() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(sharpen), object: nil)
        perform(#selector(sharpen), with: nil, afterDelay: 0.12, inModes: [.common])
    }

    /// Po dojetí rolování nebo zoomu překreslí viditelné stránky v plném rozlišení.
    @objc private func sharpen() {
        guard !isClosed else { return }
        if scroller.isZooming || writingPage != nil {
            scheduleSharpening()
            return
        }
        let visible = visibleRect
        let zoom = scroller.zoomScale
        for (page, pageView) in live {
            requestBase(for: pageView)
            let part = frames[page].intersection(visible)
            if part.isNull || part.isEmpty {
                pageView.setInkScale(restingInkScale(for: page))
                pageView.clearDetail()
            } else {
                let wanted = zoom > fitZoom * 1.08 ? zoom : fitZoom
                pageView.setInkScale(min(max(wanted, 0.5), maxInkScale(for: page)))
                let local = part.offsetBy(dx: -frames[page].minX, dy: -frames[page].minY)
                requestDetail(for: pageView, visiblePart: local, zoom: zoom)
            }
        }
    }

    private func requestDetail(for pageView: PageView, visiblePart: CGRect, zoom: CGFloat) {
        let page = pageView.pageIndex
        let needed = zoom * screenScale
        guard needed > baseDensity(for: page) * 1.08 else {
            pageView.clearDetail()
            return
        }
        let full = CGRect(origin: .zero, size: frames[page].size)
        // Celé jednotky, aby výřez seděl přesně na podklad.
        let region = visiblePart
            .insetBy(dx: -0.25 * visiblePart.width, dy: -0.25 * visiblePart.height)
            .integral
            .intersection(full)
        guard region.width >= 1, region.height >= 1 else { return }
        let limit = (Metrics.maxImagePixels / (region.width * region.height)).squareRoot()
        let density = min(needed, limit)

        let isCovered = pageView.detailRegion.contains(visiblePart)
            && abs(pageView.detailDensity / density - 1) < 0.1
        pageView.detailOperation?.cancel()
        if isCovered { return }

        pageView.detailOperation = renderer.render(
            meta, page: page, region: region, density: density, urgent: true
        ) { [weak pageView] image in
            guard let pageView, pageView.pageIndex == page, let image else { return }
            pageView.showDetail(image, region: region, density: density)
        }
    }

    // MARK: Psaní (PageViewOwner)

    func pageViewDidBeginTool(_ pageView: PageView) {
        toolSession += 1
        writingPage = pageView
        state.onActivity?()
        lockScrolling(true)
        watchWriting()
    }

    func pageViewDidEndTool(_ pageView: PageView) {
        endWriting()
        if !isFirstResponder, !pageView.canvas.isFirstResponder {
            showTools()
        }
    }

    private func endWriting() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(checkWriting), object: nil)
        writingPage = nil
        lockScrolling(false)
    }

    /// Během psaní dlaň stránkou nepohne.
    private func lockScrolling(_ locked: Bool) {
        state.onWriting?(locked)
        updateScrollingLock()
    }

    /// V druhém okně se právě píše, dlaň může ležet i tady.
    func setNeighbourWriting(_ isWriting: Bool) {
        isNeighbourWriting = isWriting
        updateScrollingLock()
    }

    private func updateScrollingLock() {
        let locked = writingPage != nil || isNeighbourWriting
        if locked, scroller.isDecelerating {
            scroller.setContentOffset(scroller.contentOffset, animated: false)
        }
        scroller.panGestureRecognizer.isEnabled = !locked
        scroller.pinchGestureRecognizer?.isEnabled = !locked
    }

    private func watchWriting() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(checkWriting), object: nil)
        perform(#selector(checkWriting), with: nil, afterDelay: 1, inModes: [.common])
    }

    /// Pojistka: kdyby konec tahu nepřišel, rolování nesmí zůstat zamčené.
    @objc private func checkWriting() {
        guard let pageView = writingPage else { return }
        let gesture = pageView.canvas.drawingGestureRecognizer.state
        if gesture == .began || gesture == .changed {
            watchWriting()
        } else {
            endWriting()
        }
    }

    func pageViewDrawingDidChange(_ pageView: PageView) {
        let page = pageView.pageIndex
        let previous = ink.drawing(at: page)
        let current = pageView.canvas.drawing
        // Ozvěna po vložení kresby programem, ne změna od uživatele. Bez dotyku
        // pera může tahů jedině přibýt (vložení ze schránky), nikdy ubýt.
        if !pageView.wasTouched, current.strokes.count <= previous.strokes.count { return }

        ink.set(current, at: page)

        // Jeden tah gumou je jeden krok Zpět, i když smaže víc čar.
        let isErasing = pageView.canvas.tool is PKEraserTool
        if isErasing, let last = lastErase, last.page == page, last.session == toolSession {
            return
        }
        lastErase = isErasing ? (page: page, session: toolSession) : nil
        rememberStep(page: page, drawing: previous)
    }

    // MARK: Zpět a Znovu

    private func rememberStep(page: Int, drawing: PKDrawing) {
        let step = UndoStep(page: page, drawing: drawing)
        steps.registerUndo(withTarget: self, selector: #selector(restore(_:)), object: step)
        refreshUndoButtons()
    }

    @objc private func restore(_ object: Any?) {
        guard let step = object as? UndoStep, frames.indices.contains(step.page) else { return }
        lastErase = nil
        // Během Zpět se tím zapíše krok pro Znovu a naopak.
        rememberStep(page: step.page, drawing: ink.drawing(at: step.page))
        ink.set(step.drawing, at: step.page)
        if let pageView = live[step.page] {
            replaceCanvas(of: pageView, showing: step.drawing)
        }
        if !frames[step.page].intersects(visibleRect) {
            scrollToPage(step.page, animated: true)
        }
    }

    private func replaceCanvas(of pageView: PageView, showing drawing: PKDrawing) {
        if writingPage === pageView {
            endWriting()
        }
        if pageView.canvas.isFirstResponder {
            becomeFirstResponder()
        }
        detachFromTools(pageView)
        pageView.replaceCanvas(showing: drawing)
        attachToTools(pageView)
    }

    private func refreshUndoButtons() {
        // Až se krok uzavře, tedy v příštím průchodu smyčkou.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state.canUndo = self.steps.canUndo
            self.state.canRedo = self.steps.canRedo
        }
    }

    func undo() {
        guard writingPage == nil, steps.canUndo else { return }
        steps.undo()
        refreshUndoButtons()
    }

    func redo() {
        guard writingPage == nil, steps.canRedo else { return }
        steps.redo()
        refreshUndoButtons()
    }

    // MARK: Nálezy hledání

    func startFinding(_ query: SearchQuery) {
        let meta = self.meta
        let first = visiblePage
        finding = Task { [weak self] in
            self?.state.find = FindState(text: query.text)
            // Nejdřív otevřená stránka, ať je nález vidět hned.
            let near = await HitLocator.locate(query, in: meta, pages: [first])
            guard !Task.isCancelled else { return }
            if !near.isEmpty {
                self?.showHits(near, at: 0)
            }
            let pages = await SearchIndex.shared.pages(matching: query, in: meta.id)
            let all = await HitLocator.locate(query, in: meta, pages: pages)
            guard !Task.isCancelled, let self else { return }
            guard let index = all.firstIndex(where: { $0.page >= first }) ?? all.indices.first else {
                if near.isEmpty { self.stopFinding() }
                return
            }
            self.hits = all
            self.currentHit = index
            self.state.find = FindState(text: query.text, index: index, total: all.count)
            self.live.values.forEach(self.showHits(on:))
            if near.isEmpty { self.revealCurrentHit() }
        }
    }

    private func showHits(_ found: [PlacedHit], at index: Int) {
        hits = found
        currentHit = index
        live.values.forEach(showHits(on:))
        revealCurrentHit()
    }

    func showHit(offsetBy step: Int) {
        guard !hits.isEmpty, state.find?.index != nil else { return }
        currentHit = (currentHit + step + hits.count) % hits.count
        state.find?.index = currentHit
        live.values.forEach(showHits(on:))
        revealCurrentHit()
    }

    func stopFinding() {
        finding?.cancel()
        finding = nil
        hits = []
        state.find = nil
        live.values.forEach(showHits(on:))
    }

    private func showHits(on pageView: PageView) {
        var others: [CGRect] = []
        var current: [CGRect] = []
        for (index, hit) in hits.enumerated() where hit.page == pageView.pageIndex {
            if index == currentHit {
                current += hit.rects
            } else {
                others += hit.rects
            }
        }
        pageView.showHits(others, current: current)
    }

    /// Posune dokument, jen když nález není dobře vidět.
    private func revealCurrentHit() {
        guard laidOutSize != .zero, hits.indices.contains(currentHit) else { return }
        let hit = hits[currentHit]
        guard frames.indices.contains(hit.page), let rect = hit.rects.first else { return }
        let target = rect.offsetBy(dx: frames[hit.page].minX, dy: frames[hit.page].minY)
        let visible = visibleRect
        let comfortable = visible.insetBy(dx: 0, dy: visible.height * 0.15)
        guard !comfortable.contains(CGPoint(x: target.midX, y: target.midY)) else { return }
        let zoom = scroller.zoomScale
        let x = visible.minX <= target.minX && visible.maxX >= target.maxX
            ? scroller.contentOffset.x
            : target.midX * zoom - scroller.bounds.width / 2
        let y = target.midY * zoom - scroller.bounds.height / 3
        let isNear = abs(target.midY - visible.midY) < visible.height * 2
        scroller.setContentOffset(clamped(CGPoint(x: x, y: y)), animated: isNear)
    }

    // MARK: Nová stránka

    @objc private func addPage() {
        guard meta.kind == .notebook, let last = meta.pages.last else { return }
        var updated = meta
        updated.pages.append(last)
        updated.modifiedAt = Date()
        do {
            try saveMeta(updated)
        } catch {
            report("Stránku se nepodařilo přidat. \(error.localizedDescription)")
            return
        }
        meta = updated
        computeFrames()
        applyContentSize()
        state.pageCount = meta.pages.count
        viewportChanged()
        scrollToPage(meta.pages.count - 1, animated: true)
    }
}
