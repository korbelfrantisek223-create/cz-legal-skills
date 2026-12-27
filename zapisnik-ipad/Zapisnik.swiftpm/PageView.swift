import UIKit
import PencilKit

/// Plátno, které nechává kroky Zpět na editoru. Editor si je pamatuje sám pro
/// celý dokument, takže fungují i po odrolování na jinou stránku.
final class PageCanvas: PKCanvasView {
    private let silentUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.disableUndoRegistration()
        return manager
    }()

    override var undoManager: UndoManager? {
        silentUndoManager
    }
}

@MainActor
protocol PageViewOwner: AnyObject {
    func pageViewDidBeginTool(_ pageView: PageView)
    func pageViewDidEndTool(_ pageView: PageView)
    func pageViewDrawingDidChange(_ pageView: PageView)
}

/// Jedna stránka: podklad, ostrý výřez při přiblížení a nad tím plátno.
/// Všechno leží v jednom pohledu, takže se rukopis vůči textu nemůže posunout.
final class PageView: UIView, PKCanvasViewDelegate {
    private(set) var canvas = PageView.makeCanvas()
    weak var owner: PageViewOwner?

    private(set) var pageIndex = -1
    /// Pero se plátna dotklo od chvíle, kdy do něj program vložil kresbu.
    private(set) var wasTouched = false
    /// Do současného plátna už někdo psal, takže si pamatuje své vlastní tahy.
    private(set) var isCanvasUsed = false

    var baseOperation: Operation?
    var detailOperation: Operation?
    /// Hustota podkladu, o kterou už bylo požádáno.
    var requestedBaseDensity: CGFloat = 0
    private(set) var detailRegion: CGRect = .null
    private(set) var detailDensity: CGFloat = 0

    private let baseView = UIImageView()
    private let detailView = UIImageView()
    private let hitsLayer = CAShapeLayer()
    private let currentHitLayer = CAShapeLayer()
    private var inkScale: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Papír je vždy světlý, aby se barvy inkoustu v tmavém režimu neobracely.
        overrideUserInterfaceStyle = .light
        backgroundColor = .white
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 1)

        baseView.contentMode = .scaleToFill
        detailView.contentMode = .scaleToFill
        addSubview(baseView)
        addSubview(detailView)

        hitsLayer.fillColor = UIColor.systemOrange.withAlphaComponent(0.22).cgColor
        currentHitLayer.fillColor = UIColor.systemOrange.withAlphaComponent(0.28).cgColor
        currentHitLayer.strokeColor = UIColor.systemOrange.cgColor
        currentHitLayer.lineWidth = 1.5
        layer.addSublayer(hitsLayer)
        layer.addSublayer(currentHitLayer)

        canvas.delegate = self
        addSubview(canvas)
    }

    private static func makeCanvas() -> PageCanvas {
        let canvas = PageCanvas(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        canvas.overrideUserInterfaceStyle = .light
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.drawingPolicy = .pencilOnly
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.scrollsToTop = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        return canvas
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) se nepoužívá")
    }

    // MARK: Obsah

    func configure(page: Int, frame: CGRect, drawing: PKDrawing, inkScale: CGFloat) {
        self.frame = frame
        baseView.frame = bounds
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
        self.inkScale = 0
        setInkScale(inkScale)
        show(drawing)
        // Až nakonec: dokud plátno nemá svou kresbu, nesmí se nic ohlásit k uložení.
        pageIndex = page
    }

    /// Vloží kresbu při načtení stránky.
    private func show(_ drawing: PKDrawing) {
        wasTouched = false
        canvas.drawing = drawing
    }

    /// Vymění plátno za nové a vloží do něj kresbu (Zpět, Znovu).
    /// Použité plátno si pamatuje i tahy, které kresba už nemá, a při dalším
    /// psaní by je vrátilo. Nové plátno ani nová kresba žádnou historii nemají.
    func replaceCanvas(showing drawing: PKDrawing) {
        let old = canvas
        old.delegate = nil
        old.isUserInteractionEnabled = false

        canvas = PageView.makeCanvas()
        let scale = inkScale
        inkScale = 0
        setInkScale(scale)
        show(PKDrawing(strokes: drawing.strokes))
        isCanvasUsed = false
        canvas.delegate = self
        insertSubview(canvas, aboveSubview: old)

        // Staré plátno zmizí až po vykreslení nového, aby rukopis neproblikl.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            old.removeFromSuperview()
        }
    }

    func prepareForReuse() {
        baseOperation?.cancel()
        baseOperation = nil
        requestedBaseDensity = 0
        baseView.image = nil
        clearDetail()
        showHits([], current: [])
        pageIndex = -1
        show(PKDrawing())
    }

    func showBase(_ image: UIImage) {
        baseView.image = image
    }

    func showDetail(_ image: UIImage, region: CGRect, density: CGFloat) {
        detailView.image = image
        detailView.frame = region
        detailRegion = region
        detailDensity = density
    }

    /// Vyznačí nálezy hledání. Jen na obrazovce, do dokumentu se nic nezapisuje.
    func showHits(_ all: [CGRect], current: [CGRect]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hitsLayer.path = PageView.path(around: all)
        currentHitLayer.path = PageView.path(around: current)
        CATransaction.commit()
    }

    private static func path(around rects: [CGRect]) -> CGPath? {
        guard !rects.isEmpty else { return nil }
        let path = CGMutablePath()
        for rect in rects {
            path.addPath(UIBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -1), cornerRadius: 3).cgPath)
        }
        return path
    }

    func clearDetail() {
        detailOperation?.cancel()
        detailOperation = nil
        detailView.image = nil
        detailRegion = .null
        detailDensity = 0
    }

    // MARK: Ostrost rukopisu

    /// Plátno se vykreslí v rozlišení odpovídajícím přiblížení a zmenší se zpět
    /// na velikost stránky. Souřadnice tahů se tím nemění.
    func setInkScale(_ scale: CGFloat) {
        guard scale > 0, abs(scale - inkScale) > 0.01 else { return }
        inkScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.transform = .identity
        canvas.frame = CGRect(origin: .zero, size: size)
        canvas.minimumZoomScale = min(scale, canvas.zoomScale)
        canvas.maximumZoomScale = max(scale, canvas.zoomScale)
        canvas.zoomScale = scale
        canvas.minimumZoomScale = scale
        canvas.maximumZoomScale = scale
        canvas.contentSize = size
        canvas.contentOffset = .zero
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
        canvas.transform = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
        CATransaction.commit()
    }

    // MARK: PKCanvasViewDelegate

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        wasTouched = true
        isCanvasUsed = true
        owner?.pageViewDidBeginTool(self)
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        owner?.pageViewDidEndTool(self)
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard pageIndex >= 0 else { return }
        owner?.pageViewDrawingDidChange(self)
    }
}
