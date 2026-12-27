import PDFKit
import PencilKit
import XCTest
@testable import Zapisnik

final class ZalohaTesty: XCTestCase {
    override func setUpWithError() throws {
        try Pomocne.vyprazdniKnihovnu()
    }

    private func sesit(_ name: String, in folder: Folder, strokes: Int) throws -> DocumentMeta {
        let meta = DocumentMeta(
            id: UUID(), folderID: folder.id, name: name, kind: .notebook, paper: .lined,
            pages: [.a4], createdAt: Date(), modifiedAt: Date(), lastPage: 0
        )
        try Disk.saveMeta(meta)
        try Disk.writeInk(kresba(strokes), of: meta.id, page: 0)
        return meta
    }

    private func kresba(_ strokes: Int) -> PKDrawing {
        PKDrawing(strokes: (0..<strokes).map {
            Pomocne.tah(from: CGPoint(x: 100, y: 100 + 50 * $0), to: CGPoint(x: 500, y: 100 + 50 * $0))
        })
    }

    func testTamAZpet() async throws {
        let folder = Folder(id: UUID(), name: "Trestní právo", createdAt: Date())
        let deletedFolder = Folder(id: UUID(), name: "Smazaný předmět", createdAt: Date())
        try Disk.saveFolders([folder, deletedFolder])
        let same = try sesit("Beze změny", in: folder, strokes: 1)
        var changed = try sesit("Změněný", in: folder, strokes: 2)
        let deleted = try sesit("Smazaný", in: deletedFolder, strokes: 3)
        let pdf = try Disk.importPDF(from: Pomocne.pdf(["Skutková podstata"], name: "Výcuc č. 1"), folderID: folder.id)
        let original = try Data(contentsOf: Disk.sourcePDF(of: pdf.id))

        let backup = try await Backup.create()
        XCTAssertEqual(backup.pathExtension, "aar")

        // Po záloze: jeden sešit se změní, jeden předmět i PDF zmizí.
        try Disk.writeInk(kresba(5), of: changed.id, page: 0)
        changed.modifiedAt = Date()
        try Disk.saveMeta(changed)
        try Disk.deleteDocument(deleted.id)
        try Disk.deleteDocument(pdf.id)
        try Disk.saveFolders([folder])

        let outcome = try await Backup.restore(from: backup)
        XCTAssertEqual(outcome, Backup.Outcome(added: 2, copied: 1, unchanged: 1))
        XCTAssertEqual(Set(Disk.loadFolders().map(\.name)), ["Trestní právo", "Smazaný předmět"])

        let documents = Disk.loadDocuments()
        XCTAssertEqual(documents.count, 5)
        func strokes(_ name: String) throws -> Int {
            let meta = try XCTUnwrap(documents.first { $0.name == name }, name)
            return try Disk.readInk(of: meta.id, page: 0).strokes.count
        }
        XCTAssertEqual(try strokes("Beze změny"), 1)
        XCTAssertEqual(try strokes("Změněný"), 5, "novější poznámky se nesmí přepsat")
        XCTAssertEqual(try strokes("Změněný (ze zálohy)"), 2)
        XCTAssertEqual(try strokes("Smazaný"), 3)
        XCTAssertEqual(try Data(contentsOf: Disk.sourcePDF(of: pdf.id)), original)
        XCTAssertEqual(documents.first { $0.id == same.id }, same)

        // Druhá obnova téže zálohy už nic nepřidá.
        let again = try await Backup.restore(from: backup)
        XCTAssertEqual(again, Backup.Outcome(added: 0, copied: 0, unchanged: 4))
    }

    /// Export musí mít všechny stránky, text zůstat textem a poznámky být vidět.
    func testExportPDF() async throws {
        let folder = Folder(id: UUID(), name: "Předmět", createdAt: Date())
        try Disk.saveFolders([folder])
        let meta = try Disk.importPDF(from: Pomocne.pdf(["První strana", "Druhá strana"], name: "Výcuc: část 1/2"), folderID: folder.id)
        let mark = Pomocne.tah(
            from: CGPoint(x: 100, y: 600), to: CGPoint(x: 600, y: 600), type: .marker,
            color: UIColor(red: 1, green: 0.84, blue: 0, alpha: 1), width: 20
        )
        try Disk.writeInk(PKDrawing(strokes: [mark]), of: meta.id, page: 1)

        let url = try await PDFExporter.export(meta)
        let exported = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(exported.pageCount, 2)
        XCTAssertEqual(exported.page(at: 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Druhá strana")
        let size = try XCTUnwrap(exported.page(at: 1)).bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 595, accuracy: 1)

        func color(page: Int) throws -> [UInt8] {
            let image = try XCTUnwrap(exported.page(at: page)).thumbnail(of: CGSize(width: 800, height: 1132), for: .mediaBox)
            var pixel = [UInt8](repeating: 0, count: 4)
            let source = try XCTUnwrap(image.cgImage)
            let scale = CGFloat(source.width) / 800
            pixel.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )!
                let x = 350 * scale, y = CGFloat(source.height) - 600 * scale
                context.draw(source, in: CGRect(x: -x, y: -y, width: CGFloat(source.width), height: CGFloat(source.height)))
            }
            return pixel
        }
        let plain = try color(page: 0)
        let marked = try color(page: 1)
        print("MĚŘENÍ barvy v exportu: čistá strana \(plain), zvýrazněná \(marked)")
        XCTAssertGreaterThan(plain[2], 240)
        XCTAssertLessThan(marked[2], 200, "zvýraznění v exportu chybí")
        XCTAssertGreaterThan(marked[0], 200)
    }

    func testCiziSoubor() async throws {
        let folder = Folder(id: UUID(), name: "Předmět", createdAt: Date())
        try Disk.saveFolders([folder])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cizi.aar")
        try Data("tohle není záloha".utf8).write(to: url)
        do {
            _ = try await Backup.restore(from: url)
            XCTFail("Cizí soubor se nesmí přijmout")
        } catch {
            print("HLÁŠENÍ \(error.localizedDescription)")
        }
        XCTAssertEqual(Disk.loadFolders(), [folder])
    }

    func testPoskozenaZaloha() async throws {
        let folder = Folder(id: UUID(), name: "Předmět", createdAt: Date())
        try Disk.saveFolders([folder])
        _ = try sesit("Sešit", in: folder, strokes: 4)
        let backup = try await Backup.create()
        let data = try Data(contentsOf: backup)
        let cut = FileManager.default.temporaryDirectory.appendingPathComponent("useknuta.aar")
        try data.prefix(data.count / 2).write(to: cut)
        try Pomocne.vyprazdniKnihovnu()
        do {
            _ = try await Backup.restore(from: cut)
            XCTFail("Useknutá záloha se nesmí tvářit jako úplná")
        } catch {
            print("HLÁŠENÍ \(error.localizedDescription)")
        }
    }
}
