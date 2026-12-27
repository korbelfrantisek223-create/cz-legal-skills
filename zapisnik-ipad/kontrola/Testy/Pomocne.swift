import PDFKit
import PencilKit
import XCTest
@testable import Zapisnik

/// Společné pomůcky pro testy.
enum Pomocne {
    static func vyprazdniKnihovnu() throws {
        if Disk.exists(Disk.root) {
            try FileManager.default.removeItem(at: Disk.root)
        }
    }

    /// PDF s odstavci textu, jedna položka = jedna stránka A4.
    static func pdf(_ pages: [String], name: String = "Vzor") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name + ".pdf")
        try Disk.makeDirectory(url.deletingLastPathComponent())
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { context in
            for page in pages {
                context.beginPage()
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 5
                style.paragraphSpacing = 10
                page.draw(
                    in: bounds.insetBy(dx: 60, dy: 60),
                    withAttributes: [.font: UIFont(name: "Georgia", size: 13)!, .paragraphStyle: style]
                )
            }
        }
        return url
    }

    static func tah(from start: CGPoint, to end: CGPoint, type: PKInk.InkType = .pen, color: UIColor = .black, width: CGFloat = 4) -> PKStroke {
        let points = (0...20).map { step -> PKStrokePoint in
            let t = CGFloat(step) / 20
            return PKStrokePoint(
                location: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t),
                timeOffset: TimeInterval(t), size: CGSize(width: width, height: width),
                opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
            )
        }
        return PKStroke(ink: PKInk(type, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }
}
