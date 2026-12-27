import PDFKit
import XCTest
@testable import Zapisnik

final class HledaniTesty: XCTestCase {
    private func folded(_ text: String) -> String {
        String(decoding: FoldedText(text).bytes, as: UTF8.self)
    }

    func testPrevodTextu() {
        XCTAssertEqual(folded("  Náhrada\n ŠKODY "), "nahrada skody")
        XCTAssertEqual(folded("ob-\nčanský zákoník"), "obcansky zakonik")
        XCTAssertEqual(folded("Praha -\nBrno"), "praha - brno")
        XCTAssertEqual(folded("§ 2079 odst. 1"), "§2079 odst. 1")
        XCTAssertEqual(folded("§\u{A0}2079"), "§2079")
        XCTAssertEqual(folded("ﬁnanční „úřad“"), "financni \"urad\"")
        XCTAssertEqual(folded("příliš žluťoučký kůň úpěl ďábelské ódy"), "prilis zlutoucky kun upel dabelske ody")
        XCTAssertEqual(folded(""), "")
        XCTAssertEqual(folded("Pr\u{30C}i\u{301}lis\u{30C}\r\nz\u{AD}lut\u{FEFF}y"), "prilis zluty")
        XCTAssertEqual(folded("a😀 b"), "a😀 b")
    }

    func testMistoVPuvodnimTextu() {
        let text = "Kdo způsobí škodu ob-\nčanovi, hradí ﬁnanční újmu."
        for word in ["škodu", "ob-\nčanovi", "ﬁnanční", "újmu"] {
            let query = SearchQuery(word)!
            let source = FoldedText(text)
            let range = query.hits(in: source.bytes).first!.first!
            XCTAssertEqual((text as NSString).substring(with: source.sourceRange(of: range)), word)
        }
    }

    private func match(_ query: String, _ text: String) -> SearchQuery.Match? {
        SearchQuery(query)?.match(in: FoldedText(text).bytes)
    }

    func testShoda() {
        XCTAssertEqual(match("nahrada skody", "O náhrada škody se žádá"), .phrase)
        XCTAssertEqual(match("náhrada škody", "Na náhradu\nškody má právo"), .forms)
        XCTAssertEqual(match("škoda", "bez škody"), .forms)
        XCTAssertEqual(match("škoda náhrada", "žádá náhradu škody"), .words)
        XCTAssertEqual(match("odst. 1", "podle odst. 12"), nil)
        XCTAssertEqual(match("smlouva odst. 1", "smlouvy odst. 12"), nil)
        XCTAssertEqual(match("smlouva odst. 1", "smlouvy odst. 1"), .forms)
        XCTAssertEqual(match("§ 207", "podle § 2079 OZ"), nil)
        XCTAssertEqual(match("§2079", "podle § 2079 OZ"), .phrase)
        XCTAssertEqual(match("2079", "podle § 2079 OZ"), .phrase)
        XCTAssertEqual(match("89/2012", "zákon č. 89/2012 Sb."), .phrase)
        XCTAssertEqual(match("9/2012", "zákon č. 89/2012 Sb."), nil)
        XCTAssertEqual(match("právní", "soukromoprávní"), .phrase)
        XCTAssertEqual(match("pes", "v kapesném"), nil)
        XCTAssertEqual(match("kupní nájem", "kupní smlouva"), nil)
        XCTAssertNil(SearchQuery("a"))
        XCTAssertNil(SearchQuery("  "))
    }

    func testKolikNalezu() {
        func texts(_ query: String, _ text: String) -> [[String]] {
            let source = FoldedText(text)
            return SearchQuery(query)!.hits(in: source.bytes).map { hit in
                hit.map { (text as NSString).substring(with: source.sourceRange(of: $0)) }
            }
        }
        XCTAssertEqual(
            texts("náhrada škody", "Náhrada škody. O náhradě škody rozhodne soud. Škoda je újma."),
            [["Náhrada škody"], ["náhradě škody"]]
        )
        XCTAssertEqual(texts("škoda", "Škoda a škody, uškodit"), [["Škoda"], ["škody"]])
        XCTAssertEqual(texts("soud škoda", "O škodě rozhodne soud."), [["škodě", "soud"]])
        XCTAssertEqual(texts("§ 2913", "(§ 2913 a § 29130)"), [["§ 2913"]])
    }

    func testUkazka() {
        let text = String(repeating: "slovo ", count: 40) + "náhrada\nškody" + String(repeating: " konec", count: 60)
        let source = FoldedText(text)
        let range = SearchQuery("náhrada škody")!.hits(in: source.bytes)[0][0]
        let snippet = Snippet(text: text, range: source.sourceRange(of: range))
        XCTAssertEqual(snippet.match, "náhrada škody")
        XCTAssertTrue(snippet.before.hasPrefix("…slovo"), snippet.before)
        XCTAssertTrue(snippet.after.hasSuffix("konec…"), snippet.after)
        let whole = Snippet(text: "škoda", range: NSRange(location: 0, length: 5))
        XCTAssertEqual([whole.before, whole.match, whole.after], ["", "škoda", ""])
    }

    func testCelaCesta() async throws {
        try Pomocne.vyprazdniKnihovnu()
        let first = try Disk.importPDF(from: Pomocne.pdf(["Úvod do studia.", "Kupní smlouva podle § 2079 občanského zákoníku."]), folderID: UUID())
        let second = try Disk.importPDF(from: Pomocne.pdf(["O kupní smlouvě a o kupních smlouvách."]), folderID: UUID())
        let blank = try Disk.importPDF(from: Pomocne.pdf([""]), folderID: UUID())
        let index = SearchIndex()
        for id in [first.id, second.id] {
            guard case .text = await index.prepare(id) else { return XCTFail("chybí text") }
        }
        guard case .empty = await index.prepare(blank.id) else { return XCTFail("sken má být prázdný") }
        XCTAssertTrue(Disk.exists(Disk.text(of: first.id)))

        let ids = [second.id, first.id, blank.id]
        let results = await index.search(SearchQuery("kupni smlouva")!, in: ids)
        XCTAssertEqual(results.map(\.id), [first.id, second.id])
        XCTAssertEqual(results.first?.pages.map(\.page), [1])
        XCTAssertEqual(results.first?.pages.first?.snippet?.match, "Kupní smlouva")
        let none = await index.search(SearchQuery("hypotéka")!, in: ids)
        XCTAssertTrue(none.isEmpty)
    }

    /// Vyznačení musí ležet přesně na slově i u otočené a oříznuté stránky.
    func testVyznaceniSediNaSlove() async throws {
        let source = try Pomocne.pdf(["\n\n\n\n        paragraf"])
        for (rotation, crop) in [(0, false), (90, false), (180, false), (270, false), (0, true), (90, true)] {
            let pdf = PDFDocument(url: source)!
            let page = pdf.page(at: 0)!
            page.rotation = rotation
            if crop {
                page.setBounds(CGRect(x: 40, y: 300, width: 400, height: 500), for: .cropBox)
            }
            let changed = source.deletingLastPathComponent().appendingPathComponent("zmena-\(rotation)-\(crop).pdf")
            XCTAssertTrue(pdf.write(to: changed))
            let meta = try Disk.importPDF(from: changed, folderID: UUID())
            let hits = await HitLocator.locate(SearchQuery("paragraf")!, in: meta, pages: [0])
            XCTAssertEqual(hits.count, 1, "otočení \(rotation), ořez \(crop)")
            guard let rect = hits.first?.rects.first else { continue }

            let size = meta.pages[0].inkSize
            let image = PagePainter.image(
                of: meta, page: 0, pdf: PDFDocument(url: Disk.sourcePDF(of: meta.id)),
                region: CGRect(origin: .zero, size: size), density: 1, ink: nil
            )
            let ink = try XCTUnwrap(tmavaOblast(image), "prázdná stránka")
            XCTAssertTrue(rect.insetBy(dx: -4, dy: -4).contains(ink), "otočení \(rotation), ořez \(crop): \(rect) nepokrývá \(ink)")
            XCTAssertLessThan(rect.width * rect.height, 4 * ink.width * ink.height, "vyznačení je moc velké")
        }
    }

    private func tmavaOblast(_ image: UIImage) -> CGRect? {
        guard let source = image.cgImage else { return nil }
        let width = source.width, height = source.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        var result = CGRect.null
        for y in 0..<height {
            for x in 0..<width where pixels[y * width + x] < 128 {
                result = result.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return result.isNull ? nil : result
    }

    func testRychlost() async throws {
        let text = String(repeating: "Smluvní strany si ujednaly náhradu škody podle § 2079 občanského zákoníku. ", count: 40)
        let meta = try Disk.importPDF(from: Pomocne.pdf(Array(repeating: text, count: 300)), folderID: UUID())
        let index = SearchIndex()
        var start = Date()
        _ = await index.prepare(meta.id)
        print("MĚŘENÍ příprava 300 stran: \(Date().timeIntervalSince(start)) s")
        start = Date()
        let results = await index.search(SearchQuery("nahrada skody")!, in: [meta.id])
        let elapsed = Date().timeIntervalSince(start)
        print("MĚŘENÍ hledání v 300 stranách: \(elapsed) s")
        XCTAssertEqual(results.first?.pages.count, 300)
        let late = await index.snippet(for: SearchQuery("nahrada skody")!, in: meta.id, page: 299)
        XCTAssertEqual(late?.match, "náhradu škody")
        XCTAssertLessThan(elapsed, 3)
    }
}
