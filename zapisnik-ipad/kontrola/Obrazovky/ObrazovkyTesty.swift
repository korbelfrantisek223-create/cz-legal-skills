import XCTest

/// Projde appku jako člověk: klepe, píše a dívá se na obrazovku.
final class ObrazovkyTesty: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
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
        cara(y, from: 0.25, to: 0.7)
    }

    private func cara(_ y: Double, from: Double, to: Double) {
        // Pomalu: přetížený simulátor by z rychlého tahu část zahodil.
        bod(from, y).press(forDuration: 0.3, thenDragTo: bod(to, y), withVelocity: 200, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// Obrazovka ve stupních šedi, vždy tak, jak ji vidí uživatel.
    private struct Obraz {
        private let pixels: [UInt8]
        private let width: Int
        private let height: Int
        /// Snímek je vždy nastojato, i když iPad leží naležato vlevo.
        private let isRotated: Bool

        init(naLezato: Bool) {
            let image = XCUIScreen.main.screenshot().image.cgImage!
            let width = image.width, height = image.height
            var pixels = [UInt8](repeating: 255, count: width * height)
            pixels.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                )!
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            self.pixels = pixels
            self.width = width
            self.height = height
            isRotated = naLezato && height > width
        }

        var vyska: Int { isRotated ? width : height }

        /// x jako podíl šířky, y v bodech snímku.
        func jeCerny(_ x: Double, _ y: Int) -> Bool {
            if isRotated {
                return pixels[Int(x * Double(height)) * width + (width - 1 - y)] < 90
            }
            return pixels[y * width + Int(x * Double(width))] < 90
        }
    }

    private var obraz: Obraz {
        Obraz(naLezato: app.frame.width > app.frame.height)
    }

    /// Je v daném místě obrazovky vodorovná černá čára?
    private func jeCara(_ y: Double) -> Bool {
        jeCara(y, from: 0.32, to: 0.62)
    }

    private func jeCara(_ y: Double, from: Double, to: Double) -> Bool {
        let obraz = self.obraz
        let row = Int(y * Double(obraz.vyska))
        let dark = (0..<20).filter { step in
            let x = from + (to - from) * Double(step) / 20
            return (row - 25...row + 25).contains { obraz.jeCerny(x, $0) }
        }
        return dark.count > 14
    }

    /// Kolik čar protíná svislici uprostřed prázdného sešitu.
    private func pocetCar() -> Int {
        let obraz = self.obraz
        var count = 0
        var wasDark = false
        for y in Int(0.12 * Double(obraz.vyska))..<Int(0.85 * Double(obraz.vyska)) {
            let isDark = obraz.jeCerny(0.5, y)
            if isDark, !wasDark { count += 1 }
            wasDark = isDark
        }
        return count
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

    /// Zákon vlevo, poznámky vpravo; psát jde do obou a Zpět patří oknu, kde se psalo.
    func testDveOkna() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.buttons["Občanské právo"].firstMatch.tap()
        app.buttons["Závazky – výcuc"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Dvě okna"].waitForExistence(timeout: 10))
        app.buttons["Dvě okna"].tap()
        XCTAssertTrue(app.buttons["Nový linkovaný sešit"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        snimek("11 výběr druhého okna")
        app.buttons["Nový linkovaný sešit"].tap()
        XCTAssertTrue(app.buttons["Zavřít okno"].firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)

        // Vpravo dvě čáry, vlevo jedna.
        let left = (0.1, 0.4), right = (0.6, 0.9)
        func leva(_ y: Double) -> Bool { jeCara(y, from: 0.14, to: 0.36) }
        func prava(_ y: Double) -> Bool { jeCara(y, from: 0.64, to: 0.86) }
        cara(0.4, from: right.0, to: right.1)
        cara(0.5, from: right.0, to: right.1)
        cara(0.655, from: left.0, to: left.1)
        snimek("12 dvě okna")
        XCTAssertEqual([prava(0.4), prava(0.5), leva(0.655)], [true, true, true], "do obou oken jde psát")

        let undo = app.buttons["Zpět"].firstMatch
        undo.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual([prava(0.4), prava(0.5), leva(0.655)], [true, true, false], "Zpět platí pro levé okno")
        cara(0.6, from: right.0, to: right.1)
        undo.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual([prava(0.4), prava(0.5), prava(0.6)], [true, true, false], "Zpět platí pro pravé okno")

        // Posun předělu a otočení nesmí nic ztratit.
        let handle = app.descendants(matching: .any)["Předěl oken"].firstMatch
        XCTAssertTrue(handle.exists)
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: bod(0.35, 0.5))
        Thread.sleep(forTimeInterval: 1)
        snimek("13 posunutý předěl")
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        snimek("14 nastojato")
        XCTAssertEqual(app.buttons.matching(identifier: "Zavřít okno").count, 2)

        // Zavřít první okno: sešit zůstane sám, i s oběma čarami.
        app.buttons["Zavřít okno"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(app.buttons["Zavřít okno"].exists)
        XCTAssertTrue(app.buttons["Dvě okna"].exists)
        snimek("15 zbylé okno")
        XCTAssertEqual(pocetCar(), 2, "sešit má mít obě čáry")
        app.buttons["Hotovo"].tap()
        Thread.sleep(forTimeInterval: 1)
        app.terminate()
        app.launch()
        Thread.sleep(forTimeInterval: 2)
        snimek("16 pokračovat")
        app.buttons["Pokračovat: Sešit 1, strana 1"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Hotovo"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        snimek("17 uložený sešit")
        XCTAssertEqual(pocetCar(), 2, "uložit se mají obě čáry")
        app.buttons["Hotovo"].tap()
    }

    func testKancelar() {
        app.buttons["Kancelář"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Nájem kanceláře"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Občanské právo"].exists, "studium se do kanceláře neplete")
        app.buttons["Nový spis"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Vzorový spis")
        app.alerts.buttons["Vytvořit"].tap()
        XCTAssertTrue(app.buttons["Vzorový spis"].firstMatch.waitForExistence(timeout: 5))
        snimek("18 kancelář")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Vzorový spis"].firstMatch.waitForExistence(timeout: 10), "vybraná část se pamatuje")
        app.buttons["Studium"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Občanské právo"].firstMatch.waitForExistence(timeout: 5))
    }

    func testZaloha() {
        app.buttons["Záloha"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Zálohovat knihovnu"].waitForExistence(timeout: 5))
        snimek("9 nabídka zálohy")
        app.buttons["Zálohovat knihovnu"].tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        let shown = sheet.waitForExistence(timeout: 120)
        Thread.sleep(forTimeInterval: 3)
        snimek("10 sdílení zálohy")
        XCTAssertTrue(shown, "nabídka sdílení se neobjevila")
    }
}
