import XCTest
@testable import Zapisnik

final class OknaTesty: XCTestCase {
    func testRozlozeni() {
        for size in [CGSize(width: 1180, height: 760), CGSize(width: 820, height: 1100)] {
            for ratio in [0.0, 0.25, 0.5, 0.61, 1.0] {
                let layout = SplitLayout(size: size, ratio: ratio, isSplit: true)
                let first = layout.frame(at: 0), second = layout.frame(at: 1), divider = layout.divider
                XCTAssertEqual(layout.isSideBySide, size.width > size.height)
                XCTAssertEqual(first.union(second).union(divider), CGRect(origin: .zero, size: size))
                XCTAssertTrue(first.intersection(second).isEmpty)
                XCTAssertEqual(first.width * first.height + second.width * second.height + divider.width * divider.height, size.width * size.height, accuracy: 0.5)
                XCTAssertGreaterThan(min(first.width, first.height, second.width, second.height), 180)
            }
        }
        let single = SplitLayout(size: CGSize(width: 800, height: 600), ratio: 0.3, isSplit: false)
        XCTAssertEqual(single.frame(at: 0), CGRect(x: 0, y: 0, width: 800, height: 600))
    }

    func testPosunPredelu() {
        let layout = SplitLayout(size: CGSize(width: 1012, height: 700), ratio: 0.5, isSplit: true)
        XCTAssertEqual(layout.ratio(at: CGPoint(x: 406, y: 10)), 0.4, accuracy: 0.001)
        XCTAssertEqual(layout.ratio(at: CGPoint(x: 515, y: 10)), 0.5, "uprostřed se přichytí")
        XCTAssertEqual(layout.ratio(at: CGPoint(x: -50, y: 10)), 0.25)
        XCTAssertEqual(layout.ratio(at: CGPoint(x: 5000, y: 10)), 0.75)
    }

    func testStaraKnihovnaPatriDoStudia() throws {
        let id = UUID()
        let old = Data("[{\"id\":\"\(id.uuidString)\",\"name\":\"Trestní právo\",\"createdAt\":1000}]".utf8)
        let folders = try JSONDecoder().decode([Folder].self, from: old)
        XCTAssertEqual(folders, [Folder(id: id, name: "Trestní právo", createdAt: Date(timeIntervalSinceReferenceDate: 1000), area: .study)])

        let office = Folder(id: UUID(), name: "Spis", createdAt: Date(), area: .office)
        XCTAssertEqual(try JSONDecoder().decode(Folder.self, from: JSONEncoder().encode(office)), office)

        let meta = Data("""
        {"id":"\(id.uuidString)","folderID":"\(id.uuidString)","name":"A","kind":"pdf","paper":"blank",
        "pages":[{"width":595,"height":842}],"createdAt":1,"modifiedAt":2,"lastPage":0}
        """.utf8)
        XCTAssertNil(try JSONDecoder().decode(DocumentMeta.self, from: meta).openedAt)
    }

    @MainActor
    func testStejnyDokumentJenJednou() {
        func document(_ name: String) -> DocumentMeta {
            DocumentMeta(
                id: UUID(), folderID: UUID(), name: name, kind: .notebook, paper: .blank,
                pages: [.a4], createdAt: Date(), modifiedAt: Date(), lastPage: 0
            )
        }
        let first = document("A"), second = document("B"), third = document("C")
        let workspace = Workspace(OpenRequest(document: first))
        workspace.openBeside(OpenRequest(document: first))
        XCTAssertEqual(workspace.panes.map(\.document.name), ["A"])
        workspace.openBeside(OpenRequest(document: second))
        workspace.openBeside(OpenRequest(document: third))
        XCTAssertEqual(workspace.panes.map(\.document.name), ["A", "B"])
        XCTAssertEqual(workspace.active.document.name, "B")
        workspace.replace(workspace.panes[0], with: OpenRequest(document: second))
        XCTAssertEqual(workspace.panes.map(\.document.name), ["A", "B"])
        workspace.replace(workspace.panes[0], with: OpenRequest(document: third))
        XCTAssertEqual(workspace.panes.map(\.document.name), ["C", "B"])
        workspace.swapPanes()
        workspace.close(workspace.panes[0])
        XCTAssertEqual(workspace.panes.map(\.document.name), ["C"])
        workspace.close(workspace.panes[0])
        XCTAssertEqual(workspace.panes.count, 1, "poslední okno zůstává")
    }
}
