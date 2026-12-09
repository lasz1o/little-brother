import XCTest

/// Screenshots für den App-Store-Eintrag, je Deutsch und Englisch. Läuft nur mit
/// `LB_STORE_SCREENSHOTS=1` über `scripts/store-screenshots.sh`; Apple verlangt Aufnahmen eines
/// 6,9"-iPhones, der Simulator wird dort per UDID gewählt. Fixture-Modus: Beispielkameras in Berlin-Mitte.
final class StoreScreenshotsUITests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["LB_STORE_SCREENSHOTS"] == "1",
            "Nur über scripts/store-screenshots.sh"
        )
        continueAfterFailure = false
    }

    override func tearDown() {
        MainActor.assumeIsolated { XCUIDevice.shared.appearance = .light }
        super.tearDown()
    }

    @MainActor
    func testGermanScreenshots() {
        capture(language: "de")
    }

    @MainActor
    func testEnglishScreenshots() {
        capture(language: "en")
    }

    @MainActor
    private func capture(language: String) {
        let de = language == "de"
        let app = launchFixtureApp(
            ["-LBFixtureGlasses", "meta", "-LBFixtureGlassesSkipIntro", "-LBFixtureHideDebugTools"],
            language: language
        )
        let prefix = "store-\(language)"

        // 1 Karte mit Einzelkameras und Gruppen.
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        attachScreenshot(of: app, named: "\(prefix)-1-karte")

        // 2 Kurzinfo über der Karte (Pflichtmotiv).
        XCTAssertTrue(openCameraQuickInfo(in: app, language: language), "Kurzinfo erscheint nicht")
        let details = app.buttons["quickInfo.details"]
        XCTAssertTrue(details.exists, "Detail-Knopf der Kurzinfo fehlt")
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot(of: app, named: "\(prefix)-2-kurzinfo")

        // 3 Kameradetails (Pflichtmotiv).
        details.tap()
        XCTAssertTrue(app.descendants(matching: .any)["detail.content"].waitForExistence(timeout: 5), "Kameradetails öffnen nicht")
        Thread.sleep(forTimeInterval: 1.5)
        attachScreenshot(of: app, named: "\(prefix)-3-detail")
        tapBackButton(in: app)

        // 4 Unterwegs-Hinweise starten (Fahrrad).
        app.buttons["warningStatusButton"].tap()
        let bikeButton = app.buttons[de ? "Fahrrad" : "Bike"].firstMatch
        XCTAssertTrue(bikeButton.waitForExistence(timeout: 5))
        bikeButton.tap()
        let startButton = app.buttons["warningSession.start"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 5), "Start-Knopf im Hinweis-Sheet fehlt")
        // Kontrollierter kurzer Zug ohne Schwung, bis der Start-Knopf mit sichtbarem Abstand zum unteren Rand liegt.
        let targetMaxY = app.frame.height - 44
        for _ in 0..<4 where startButton.frame.maxY > targetMaxY {
            let beforeMaxY = startButton.frame.maxY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
            Thread.sleep(forTimeInterval: 0.3)
            if abs(startButton.frame.maxY - beforeMaxY) < 1 { break }
        }
        XCTAssertLessThanOrEqual(
            startButton.frame.maxY,
            app.frame.height - 20,
            "Start-Knopf im Hinweis-Sheet bleibt am unteren Rand abgeschnitten"
        )
        Thread.sleep(forTimeInterval: 0.8)
        attachScreenshot(of: app, named: "\(prefix)-4-hinweise")
        dismissTopSheet(labels: [de ? "Abbrechen" : "Cancel"], in: app)

        // 5 Umgebungsliste.
        tab(de ? "Umgebung" : "Nearby", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot(of: app, named: "\(prefix)-5-umgebung")

        // 6 Karte im Dunkelmodus.
        XCUIDevice.shared.appearance = .dark
        tab(de ? "Karte" : "Map", in: app).tap()
        Thread.sleep(forTimeInterval: 3)
        attachScreenshot(of: app, named: "\(prefix)-6-karte-dunkel")

        // 7 Kamerabrillen-Suche (Hellmodus, Meta-Umfeld-Treffer).
        XCUIDevice.shared.appearance = .light
        tab(de ? "Brillen" : "Glasses", in: app).tap()
        let startGlasses = app.buttons["glasses.start"]
        XCTAssertTrue(startGlasses.waitForExistence(timeout: 5), "Startknopf im Brillen-Tab fehlt")
        startGlasses.tap()
        XCTAssertTrue(app.descendants(matching: .any)["glasses.hit.meta"].waitForExistence(timeout: 5), "Trefferkarte erscheint nicht")
        Thread.sleep(forTimeInterval: 0.8)
        attachScreenshot(of: app, named: "\(prefix)-7-brillen")
        if app.buttons["glasses.stop"].exists { app.buttons["glasses.stop"].tap() }
    }

    /// Tippt sichtbare Einzelmarker nacheinander an (bevorzugt unverdeckt und nah an der Mitte),
    /// bis die Kurzinfo (`quickInfo.details`) erscheint. Falls bei der Start-Zoomstufe kein
    /// Einzelmarker erreichbar ist, zoomt es über einen zentralen Cluster hinein und versucht es erneut.
    @MainActor
    private func openCameraQuickInfo(in app: XCUIApplication, language: String) -> Bool {
        exposeMapFeatures(in: app)
        if tryOpenQuickInfoFromVisibleMarkers(in: app) {
            return true
        }
        let clusterPrefix = language == "de" ? "Gruppe mit" : "Group of"
        for _ in 0..<2 {
            guard tapCentralCluster(in: app, labelPrefix: clusterPrefix) else { break }
            Thread.sleep(forTimeInterval: 1.5)
            if tryOpenQuickInfoFromVisibleMarkers(in: app) {
                return true
            }
        }
        return false
    }

    /// MapKit meldet seine Kartenelemente (`VKPointFeature`) erst nach der ersten Kartenbewegung. Ohne
    /// Einführung steht die Karte beim Start still; dann gibt es nur die Ansichten der Marker als
    /// Schaltflächen, auch die der in Gruppen versteckten Kameras an der Position ihrer Gruppe. Ein Tipp
    /// darauf zoomt auf die Gruppe, statt die Kurzinfo zu öffnen. Deshalb die Karte einmal kurz an einer
    /// freien Stelle verschieben und auf die Kartenelemente warten.
    @MainActor
    private func exposeMapFeatures(in app: XCUIApplication) {
        let features = app.otherElements.matching(NSPredicate(format: "identifier == 'VKPointFeature'"))
        if features.firstMatch.waitForExistence(timeout: 2) { return }
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.33))
        let end = start.withOffset(CGVector(dx: 0, dy: -14))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        _ = features.firstMatch.waitForExistence(timeout: 10)
    }

    @MainActor
    private func tryOpenQuickInfoFromVisibleMarkers(in app: XCUIApplication) -> Bool {
        let details = app.buttons["quickInfo.details"]
        let features = app.otherElements.matching(NSPredicate(format: "identifier == 'VKPointFeature'"))
        let vkMarkers = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label ENDSWITH 'OpenStreetMap'"))
        let mapButtons = app.otherElements["map.view"].buttons
            .matching(NSPredicate(format: "label ENDSWITH 'OpenStreetMap'"))

        _ = vkMarkers.firstMatch.waitForExistence(timeout: 5) || mapButtons.firstMatch.waitForExistence(timeout: 5)
        // Die Schaltflächen taugen nur als Rückfall, solange MapKit gar keine Kartenelemente meldet:
        // Sie enthalten auch versteckte Gruppenmitglieder (siehe `exposeMapFeatures`).
        let queries = features.firstMatch.exists ? [vkMarkers] : [vkMarkers, mapButtons]

        let bounds = app.frame
        let safeRect = CGRect(
            x: 16,
            y: bounds.height * 0.14,
            width: max(0, bounds.width - 88),
            height: max(0, bounds.height * 0.64)
        )
        let visibleRect = CGRect(
            x: 4,
            y: 60,
            width: max(0, bounds.width - 8),
            height: max(0, bounds.height - 150)
        )
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        var candidates: [(element: XCUIElement, frame: CGRect, safe: Bool, distance: CGFloat)] = []
        for query in queries {
            let count = min(query.count, 20)
            for index in 0..<count {
                let element = query.element(boundBy: index)
                guard element.exists else { continue }
                let frame = element.frame
                guard !frame.isEmpty else { continue }
                let point = CGPoint(x: frame.midX, y: frame.midY)
                guard visibleRect.contains(point) else { continue }
                let duplicate = candidates.contains {
                    hypot($0.frame.midX - point.x, $0.frame.midY - point.y) < 8
                }
                if duplicate { continue }
                candidates.append((
                    element: element,
                    frame: frame,
                    safe: safeRect.contains(point),
                    distance: hypot(point.x - center.x, point.y - center.y)
                ))
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.safe != rhs.safe { return lhs.safe }
            return lhs.distance < rhs.distance
        }

        for candidate in candidates {
            if candidate.element.isHittable {
                candidate.element.tap()
                if details.waitForExistence(timeout: 3) {
                    return true
                }
            }
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: candidate.frame.midX, dy: candidate.frame.midY))
                .tap()
            if details.waitForExistence(timeout: 3) {
                return true
            }
        }
        return false
    }

    @MainActor
    private func tapCentralCluster(in app: XCUIApplication, labelPrefix: String) -> Bool {
        let clusters = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label BEGINSWITH %@", labelPrefix))
        guard clusters.firstMatch.waitForExistence(timeout: 5) else { return false }

        let bounds = app.frame
        let safeRect = CGRect(
            x: 16,
            y: bounds.height * 0.14,
            width: max(0, bounds.width - 88),
            height: max(0, bounds.height * 0.64)
        )
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        let frames = (0..<min(clusters.count, 15))
            .map { clusters.element(boundBy: $0) }
            .filter(\.exists)
            .map(\.frame)
            .filter { !$0.isEmpty && safeRect.contains(CGPoint(x: $0.midX, y: $0.midY)) }

        guard let target = frames.min(by: {
            hypot($0.midX - center.x, $0.midY - center.y) < hypot($1.midX - center.x, $1.midY - center.y)
        }) else {
            return false
        }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: target.midX, dy: target.midY))
            .tap()
        return true
    }
}
