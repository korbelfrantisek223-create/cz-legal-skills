import XCTest

/// Projde appku jako člověk: klepe, píše a dívá se na obrazovku.
final class ObrazovkyTesty: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
    }

    private func snimek(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func bod(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func cara(_ y: Double) {
        bod(0.25, y).press(forDuration: 0.05, thenDragTo: bod(0.7, y), withVelocity: .default, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// Je v daném místě obrazovky vodorovná černá čára?
    private func jeCara(_ y: Double) -> Bool {
        let image = XCUIScreen.main.screenshot().image.cgImage!
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let row = Int(y * Double(height))
        var dark = 0
        for step in 0..<20 {
            let x = Int((0.32 + 0.3 * Double(step) / 20) * Double(width))
            if (row - 25...row + 25).contains(where: { pixels[$0 * width + x] < 90 }) { dark += 1 }
        }
        return dark > 14
    }

    /// Chyba z 27. 12.: po Zpět a dalším tahu se vracely smazané čáry.
    func testZpetNevraciSmazaneCary() {
        app.buttons["Nový předmět"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test psaní")
        app.alerts.buttons["Vytvořit"].tap()
        app.buttons["Test psaní"].firstMatch.tap()
        app.buttons["Nový linkovaný sešit"].firstMatch.tap()
        let undo = app.buttons["Zpět"].firstMatch
        XCTAssertTrue(app.buttons["Hotovo"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)

        let lines = [0.25, 0.32, 0.39]
        lines.forEach(cara)
        snimek("1 tři čáry")
        XCTAssertEqual(lines.map(jeCara), [true, true, true], "čáry se nenakreslily")

        undo.tap()
        undo.tap()
        Thread.sleep(forTimeInterval: 1)
        snimek("2 po dvojím Zpět")
        XCTAssertEqual(lines.map(jeCara), [true, false, false])

        cara(0.46)
        cara(0.53)
        Thread.sleep(forTimeInterval: 1)
        snimek("3 po dalším psaní")
        XCTAssertEqual((lines + [0.46, 0.53]).map(jeCara), [true, false, false, true, true], "vrátily se smazané čáry")

        undo.tap()
        Thread.sleep(forTimeInterval: 1)
        app.buttons["Znovu"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual((lines + [0.46, 0.53]).map(jeCara), [true, false, false, true, true], "Znovu nefunguje")

        // Zavřít celou appku a podívat se, co je opravdu uložené.
        app.buttons["Hotovo"].tap()
        Thread.sleep(forTimeInterval: 1)
        app.terminate()
        app.launch()
        app.buttons["Test psaní"].firstMatch.tap()
        app.buttons["Sešit 1"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 3)
        snimek("4 po novém spuštění")
        XCTAssertEqual((lines + [0.46, 0.53]).map(jeCara), [true, false, false, true, true], "uložilo se něco jiného")
    }

    func testHledani() {
        snimek("5 knihovna")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("nahrada skody")
        let hit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Strana 7.'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 1)
        snimek("6 výsledky")
        hit.tap()
        XCTAssertTrue(app.staticTexts["1 z 3"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        snimek("7 nález v dokumentu")
        XCTAssertTrue(app.staticTexts["Strana 7 z 12"].exists)
        app.buttons["Skrýt nálezy"].tap()
        app.buttons["Hotovo"].tap()

        field.tap()
        field.buttons.firstMatch.tap()
        field.typeText("kupni")
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Strana 1.'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 z '")).firstMatch.waitForExistence(timeout: 10))
        for _ in 0..<5 { app.buttons["Další nález"].tap() }
        Thread.sleep(forTimeInterval: 2)
        snimek("8 další nález")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '6 z '")).firstMatch.exists)
    }

    func testZaloha() {
        app.buttons["Záloha"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Zálohovat knihovnu"].waitForExistence(timeout: 5))
        snimek("9 nabídka zálohy")
        app.buttons["Zálohovat knihovnu"].tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        let shown = sheet.waitForExistence(timeout: 40)
        Thread.sleep(forTimeInterval: 3)
        snimek("10 sdílení zálohy")
        print(app.debugDescription)
        XCTAssertTrue(shown, "nabídka sdílení se neobjevila")
    }
}
