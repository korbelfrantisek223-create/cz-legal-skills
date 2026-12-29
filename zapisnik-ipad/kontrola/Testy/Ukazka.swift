import PencilKit
import XCTest
@testable import Zapisnik

/// Naplní knihovnu ukázkovými daty pro testy obrazovek. Spouští se samostatně.
final class Ukazka: XCTestCase {
    func testNaplnKnihovnu() throws {
        try Pomocne.vyprazdniKnihovnu()
        let civil = Folder(id: UUID(), name: "Občanské právo", createdAt: Date())
        let criminal = Folder(id: UUID(), name: "Trestní právo", createdAt: Date())
        let office = Folder(id: UUID(), name: "Nájem kanceláře", createdAt: Date(), area: .office)
        try Disk.saveFolders([civil, criminal, office])
        UserDefaults.standard.removeObject(forKey: "castKnihovny")
        UserDefaults.standard.removeObject(forKey: "pomerOken")

        var pages = (1...12).map { number in
            """
            \(number). Závazky z právních jednání

            Kupní smlouvou se prodávající zavazuje, že kupujícímu odevzdá věc, která je předmětem koupě, a umožní mu nabýt vlastnické právo k ní, a kupující se zavazuje, že věc převezme a zaplatí prodávajícímu kupní cenu (§ 2079 odst. 1 OZ).

            Strany si mohou ujednat i výhradu vlastnického práva. Nebezpečí škody na věci přechází na kupujícího převzetím věci.
            """
        }
        pages[6] += "\n\nKdo poruší povinnost ze smlouvy, nahradí škodu z toho vzniklou druhé straně. Náhrada škody zahrnuje skutečnou škodu i ušlý zisk (§ 2913 a § 2952 OZ). O náhradě škody rozhoduje soud."
        _ = try Disk.importPDF(from: Pomocne.pdf(pages, name: "Závazky – výcuc"), folderID: civil.id)
        _ = try Disk.importPDF(
            from: Pomocne.pdf(["Trestný čin podvodu", "Soud uloží povinnost k náhradě škody poškozenému (§ 228 TŘ)."], name: "Trestní právo III"),
            folderID: criminal.id
        )
        _ = try Disk.importPDF(from: Pomocne.pdf([""], name: "Naskenovaná kniha"), folderID: criminal.id)
        _ = try Disk.importPDF(from: Pomocne.pdf(["Nájemní smlouva\n\nČl. I Předmět nájmu"], name: "Nájemní smlouva"), folderID: office.id)
        let index = Disk.loadDocuments().map(\.name).sorted()
        XCTAssertEqual(index, ["Nájemní smlouva", "Naskenovaná kniha", "Trestní právo III", "Závazky – výcuc"])
    }
}
