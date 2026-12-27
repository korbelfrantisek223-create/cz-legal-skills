import UIKit
import PDFKit
import PencilKit

/// Rozměry stránek PDF včetně ořezu a otočení.
enum PDFGeometry {
    static func pageSizes(of pdf: PDFDocument) -> [PageSize] {
        var result: [PageSize] = []
        for index in 0..<pdf.pageCount {
            if let page = pdf.page(at: index) {
                result.append(size(of: page))
            } else {
                result.append(.a4)
            }
        }
        return result
    }

    /// Viditelný výřez stránky v jejích vlastních (neotočených) souřadnicích.
    static func box(of page: PDFPage) -> CGRect {
        guard let cgPage = page.pageRef else {
            return page.bounds(for: .cropBox)
        }
        let media = cgPage.getBoxRect(.mediaBox)
        let crop = cgPage.getBoxRect(.cropBox).intersection(media)
        return crop.isNull || crop.isEmpty ? media : crop
    }

    static func rotation(of page: PDFPage) -> Int {
        ((page.rotation % 360) + 360) % 360
    }

    /// Převod z vlastních souřadnic stránky PDF do jednotek rukopisu.
    static func toInk(_ page: PDFPage, size: PageSize) -> CGAffineTransform {
        guard let cgPage = page.pageRef else { return .identity }
        let rect = CGRect(origin: .zero, size: size.cgSize)
        let scale = InkSpace.pageWidth / size.cgSize.width
        return cgPage
            .getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.cgSize.height))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
    }

    private static func size(of page: PDFPage) -> PageSize {
        let box = PDFGeometry.box(of: page)
        guard box.width > 1, box.height > 1 else { return .a4 }
        if rotation(of: page) % 180 == 0 {
            return PageSize(width: Double(box.width), height: Double(box.height))
        }
        return PageSize(width: Double(box.height), height: Double(box.width))
    }
}

/// Kreslí obsah stránky a rukopis. Používá se pro obrazovku, náhledy i export,
/// takže všude vypadá stránka stejně.
enum PagePainter {
    /// Nakreslí podklad stránky do aktuálního kontextu UIKitu.
    /// Souřadnice: body PDF, počátek vlevo nahoře.
    static func paintBackground(of meta: DocumentMeta, page index: Int, pdf: PDFDocument?, in context: CGContext) {
        let size = meta.pages[index].cgSize
        let rect = CGRect(origin: .zero, size: size)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(rect)
        switch meta.kind {
        case .notebook:
            if meta.paper == .lined {
                paintLines(size: size, in: context)
            }
        case .pdf:
            if let page = pdf?.page(at: index) {
                paint(page, size: size, in: context)
            }
        }
    }

    private static func paintLines(size: CGSize, in context: CGContext) {
        let spacing: CGFloat = 22.7   // 8 mm
        var y: CGFloat = 70
        context.saveGState()
        context.setStrokeColor(red: 0.72, green: 0.79, blue: 0.88, alpha: 1)
        context.setLineWidth(0.6)
        while y < size.height - 28 {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: size.width, y: y))
            y += spacing
        }
        context.strokePath()
        context.restoreGState()
    }

    private static func paint(_ page: PDFPage, size: CGSize, in context: CGContext) {
        let rect = CGRect(origin: .zero, size: size)
        let box = PDFGeometry.box(of: page)
        let isPlain = PDFGeometry.rotation(of: page) == 0
            && abs(box.minX) < 0.01
            && abs(box.minY) < 0.01

        context.saveGState()
        context.clip(to: rect)
        if isPlain {
            // Běžná stránka: vektorově, včetně poznámek z jiných aplikací.
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            page.draw(with: .cropBox, to: context)
        } else if !hasVisibleAnnotations(page), let cgPage = page.pageRef {
            // Otočená nebo oříznutá stránka: přesně danou transformací z Quartzu.
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.concatenate(
                cgPage.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true)
            )
            context.drawPDFPage(cgPage)
        } else {
            // Otočená stránka s cizími poznámkami: jako obrázek ve vysokém rozlišení.
            let scale = min(4, 4096 / max(size.width, size.height))
            let pixels = CGSize(width: size.width * scale, height: size.height * scale)
            page.thumbnail(of: pixels, for: .cropBox).draw(in: rect)
        }
        context.restoreGState()
    }

    private static func hasVisibleAnnotations(_ page: PDFPage) -> Bool {
        page.annotations.contains { annotation in
            let type = annotation.type ?? ""
            return type != "Link" && type != "Popup"
        }
    }

    /// Nakreslí rukopis do aktuálního kontextu UIKitu.
    /// Souřadnice: jednotky rukopisu (šířka stránky 800), počátek vlevo nahoře.
    static func paintInk(_ drawing: PKDrawing, inkSize: CGSize, density: CGFloat) {
        let strokes = drawing.strokes
        guard !strokes.isEmpty else { return }
        // Zvýrazňovač se násobí s podkladem, aby text pod ním zůstal černý.
        paint(strokes.filter { $0.ink.inkType == .marker }, inkSize: inkSize, density: density, blendMode: .multiply)
        paint(strokes.filter { $0.ink.inkType != .marker }, inkSize: inkSize, density: density, blendMode: .normal)
    }

    private static func paint(_ strokes: [PKStroke], inkSize: CGSize, density: CGFloat, blendMode: CGBlendMode) {
        guard !strokes.isEmpty else { return }
        let drawing = PKDrawing(strokes: strokes)
        let page = CGRect(origin: .zero, size: inkSize)
        let area = drawing.bounds.insetBy(dx: -4, dy: -4).intersection(page)
        guard !area.isNull, area.width > 0, area.height > 0 else { return }
        let rect = area.integral
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let image = drawing.image(from: rect, scale: density)
            image.draw(in: rect, blendMode: blendMode, alpha: 1)
        }
    }

    /// Obrázek stránky (nebo jejího výřezu) v jednotkách rukopisu.
    static func image(
        of meta: DocumentMeta,
        page index: Int,
        pdf: PDFDocument?,
        region: CGRect,
        density: CGFloat,
        ink: PKDrawing?
    ) -> UIImage {
        let pageSize = meta.pages[index]
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = density
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: region.size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            context.translateBy(x: -region.minX, y: -region.minY)
            // Výška stránky nebývá celé číslo. Bez přesahu by poslední řádek
            // obrazovky zůstal napůl černý.
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(region.insetBy(dx: -2, dy: -2))
            context.saveGState()
            let toInk = InkSpace.pageWidth / pageSize.cgSize.width
            context.scaleBy(x: toInk, y: toInk)
            paintBackground(of: meta, page: index, pdf: pdf, in: context)
            context.restoreGState()
            if let ink {
                paintInk(ink, inkSize: pageSize.inkSize, density: density)
            }
        }
    }
}

/// Vykresluje podklady stránek na pozadí, vždy jednu po druhé.
/// PDF má vlastní instanci, na kterou se nesahá odjinud.
final class PageRenderer: @unchecked Sendable {
    private let queue: OperationQueue
    private let sourceURL: URL
    private var pdf: PDFDocument?

    init(documentID: UUID) {
        sourceURL = Disk.sourcePDF(of: documentID)
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
    }

    /// `completion` přijde na hlavní vlákno; po zrušení operace nepřijde vůbec.
    func render(
        _ meta: DocumentMeta,
        page: Int,
        region: CGRect,
        density: CGFloat,
        urgent: Bool,
        completion: @escaping (UIImage?) -> Void
    ) -> Operation {
        let operation = BlockOperation()
        operation.queuePriority = urgent ? .high : .normal
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled else { return }
            let image: UIImage? = autoreleasepool {
                self.draw(meta, page: page, region: region, density: density)
            }
            DispatchQueue.main.async {
                if !operation.isCancelled {
                    completion(image)
                }
            }
        }
        queue.addOperation(operation)
        return operation
    }

    func cancelAll() {
        queue.cancelAllOperations()
    }

    private func draw(_ meta: DocumentMeta, page: Int, region: CGRect, density: CGFloat) -> UIImage? {
        if meta.kind == .pdf {
            if pdf == nil {
                pdf = PDFDocument(url: sourceURL)
            }
            guard pdf?.page(at: page) != nil else { return nil }
        }
        return PagePainter.image(of: meta, page: page, pdf: pdf, region: region, density: density, ink: nil)
    }
}

/// Náhledy stránek i s rukopisem. Actor zajistí, že se kreslí postupně.
actor ThumbnailWorker {
    static let shared = ThumbnailWorker()

    private var openID: UUID?
    private var openPDF: PDFDocument?

    /// Náhled první stránky na kartu v knihovně; výsledek se ukládá na disk.
    func cover(of meta: DocumentMeta) -> UIImage? {
        let url = Disk.thumbnail(of: meta.id)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let written = attributes[.modificationDate] as? Date,
           written >= meta.modifiedAt,
           let image = UIImage(contentsOfFile: url.path) {
            return image
        }
        guard let image = page(0, of: meta, width: 480) else { return nil }
        if Disk.exists(Disk.directory(of: meta.id)), let data = image.jpegData(compressionQuality: 0.85) {
            // Náhled se dá kdykoli vytvořit znovu, proto chyba zápisu nevadí.
            try? data.write(to: url, options: .atomic)
        }
        return image
    }

    func page(_ index: Int, of meta: DocumentMeta, width: CGFloat) -> UIImage? {
        guard !Task.isCancelled, meta.pages.indices.contains(index) else { return nil }
        if meta.kind == .pdf, openID != meta.id {
            openPDF = PDFDocument(url: Disk.sourcePDF(of: meta.id))
            openID = meta.id
        }
        let pdf = meta.kind == .pdf ? openPDF : nil
        let ink = try? Disk.readInk(of: meta.id, page: index)
        return autoreleasepool {
            PagePainter.image(
                of: meta,
                page: index,
                pdf: pdf,
                region: CGRect(origin: .zero, size: meta.pages[index].inkSize),
                density: width / InkSpace.pageWidth,
                ink: ink
            )
        }
    }
}

/// Export dokumentu i s poznámkami do jednoho PDF.
enum PDFExporter {
    static func export(_ meta: DocumentMeta) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try write(meta)
        }.value
    }

    private static func write(_ meta: DocumentMeta) throws -> URL {
        var pdf: PDFDocument?
        if meta.kind == .pdf {
            pdf = PDFDocument(url: Disk.sourcePDF(of: meta.id))
            guard let pdf, pdf.pageCount >= meta.pages.count else {
                throw AppError("Původní PDF se nepodařilo otevřít.")
            }
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-" + UUID().uuidString, isDirectory: true)
        try Disk.makeDirectory(directory)
        let url = directory.appendingPathComponent(fileName(for: meta.name))

        // Rukopis se načítá předem po stránkách, aby se chyba čtení neztratila.
        var failure: Error?
        let firstPage = CGRect(origin: .zero, size: meta.pages[0].cgSize)
        let renderer = UIGraphicsPDFRenderer(bounds: firstPage, format: UIGraphicsPDFRendererFormat.default())
        try renderer.writePDF(to: url) { context in
            for index in meta.pages.indices where failure == nil {
                autoreleasepool {
                    do {
                        let ink = try Disk.readInk(of: meta.id, page: index)
                        writePage(index, of: meta, pdf: pdf, ink: ink, in: context)
                    } catch {
                        failure = AppError("Poznámky na straně \(index + 1) se nepodařilo přečíst.")
                    }
                }
            }
        }
        if let failure {
            try? FileManager.default.removeItem(at: directory)
            throw failure
        }
        return url
    }

    private static func writePage(
        _ index: Int,
        of meta: DocumentMeta,
        pdf: PDFDocument?,
        ink: PKDrawing,
        in rendererContext: UIGraphicsPDFRendererContext
    ) {
        let page = meta.pages[index]
        let bounds = CGRect(origin: .zero, size: page.cgSize)
        rendererContext.beginPage(withBounds: bounds, pageInfo: [:])
        let context = rendererContext.cgContext
        PagePainter.paintBackground(of: meta, page: index, pdf: pdf, in: context)

        context.saveGState()
        context.clip(to: bounds)
        let toPoints = page.cgSize.width / InkSpace.pageWidth
        context.scaleBy(x: toPoints, y: toPoints)
        PagePainter.paintInk(ink, inkSize: page.inkSize, density: 2.5)
        context.restoreGState()
    }

    private static func fileName(for name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines)
        let cleaned = name.components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return (cleaned.isEmpty ? "Dokument" : String(cleaned.prefix(80))) + ".pdf"
    }
}
