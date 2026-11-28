import XCTest

/// Rundgang durch alle Hauptscreens im Fixture-Modus. Prüft die wichtigsten Elemente und legt
/// je Screen einen Screenshot als Anhang ab (visuelle Prüfung, auch in Dark Mode und großer Schrift).
final class ScreenTourUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testMapSheetsAndSearch() {
        let app = launchFixtureApp()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 20))
        attachScreenshot(of: app, named: "tour-01-onboarding-1")
        app.buttons["onboarding.next"].tap()
        attachScreenshot(of: app, named: "tour-01-onboarding-2")
        app.buttons["onboarding.next"].tap()
        XCTAssertTrue(app.buttons["onboarding.finish"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-01-onboarding-3")
        app.buttons["onboarding.finish"].tap()

        // Karte mit Clustern und Einzelmarkern.
        let cluster = mapFeature(in: app, labelPrefix: "Gruppe mit")
        XCTAssertTrue(cluster.waitForExistence(timeout: 10), "Keine Cluster auf der Karte")
        attachScreenshot(of: app, named: "tour-02-map")

        // Einzelkamera antippen → Kurzinfo.
        let marker = app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label ENDSWITH 'OpenStreetMap'"))
            .firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 5), "Kein Einzelmarker sichtbar")
        marker.tap()
        let details = app.buttons["quickInfo.details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5), "Kurzinfo erscheint nicht")
        attachScreenshot(of: app, named: "tour-03-quickinfo")

        // Bedienelemente bleiben bei offener Kurzinfo nutzbar: Filter ersetzt die Kurzinfo.
        app.buttons["map.filter"].tap()
        XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5), "Filter öffnet nicht über der Kurzinfo")
        attachScreenshot(of: app, named: "tour-04-filter")
        app.swipeUp()
        attachScreenshot(of: app, named: "tour-04-filter-unten")
        tapDoneButton(in: app, navigationBar: "Filter")
        XCTAssertFalse(app.buttons["quickInfo.details"].waitForExistence(timeout: 2))

        // Auch der Hinweis-Statusknopf ersetzt eine offene Kurzinfo, statt still zu scheitern.
        marker.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        app.buttons["warningStatusButton"].tap()
        let sessionSheet = app.navigationBars["Unterwegs-Hinweise"]
        XCTAssertTrue(sessionSheet.waitForExistence(timeout: 5), "Statusknopf öffnet nicht über der Kurzinfo")
        XCTAssertFalse(details.exists)
        app.swipeDown(velocity: .fast)
        XCTAssertFalse(sessionSheet.waitForExistence(timeout: 2))

        // Kurzinfo → Detail.
        marker.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        XCTAssertTrue(app.descendants(matching: .any)["detail.content"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-05-detail")
        app.swipeUp()
        attachScreenshot(of: app, named: "tour-05-detail-unten")
        tapBackButton(in: app)

        // Ortssuche (Fixture: feste Beispielorte, kein Netz).
        XCTAssertTrue(app.buttons["map.search"].waitForExistence(timeout: 5))
        app.buttons["map.search"].tap()
        XCTAssertTrue(app.navigationBars["Ort suchen"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-06-search-leer")
        app.typeText("Alex")
        let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alexanderplatz'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "Kein Suchvorschlag")
        attachScreenshot(of: app, named: "tour-06-search-vorschlag")
        suggestion.tap()
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 5))

        // Attribution → Quellen-Sheet.
        app.buttons["map.attribution"].tap()
        XCTAssertTrue(app.navigationBars["Quellen"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-07-attribution")
        let copyright = linkOrButton("licenses.osmCopyright", in: app)
        for _ in 0..<6 where !copyright.exists { app.swipeUp() }
        XCTAssertTrue(copyright.exists, "Link zu openstreetmap.org/copyright fehlt")
        tapDoneButton(in: app, navigationBar: "Quellen")

        // Cluster antippen zoomt hinein.
        let anyCluster = mapFeature(in: app, labelPrefix: "Gruppe mit")
        if anyCluster.waitForExistence(timeout: 5) {
            anyCluster.tap()
            attachScreenshot(of: app, named: "tour-08-cluster-zoom")
        }

        // Datenstand-Chip führt zu „Mehr › Datenstand & Speicher“.
        app.buttons["map.dataStatus"].tap()
        XCTAssertTrue(app.navigationBars["Datenstand & Speicher"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-09-datenstand")
    }

    @MainActor
    func testNearbyAndMorePages() {
        let app = launchFixtureApp()
        completeOnboarding(app)

        tab("Umgebung", in: app).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "tour-10-umgebung")

        // Bezugspunkt „Ort“ ohne gespeicherten Ort → Aufforderung, dann Suche.
        app.buttons["Ort"].tap()
        XCTAssertTrue(app.staticTexts["Kein Ort gewählt"].firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-11-umgebung-kein-ort")
        app.buttons["Ort suchen"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Bezugsort wählen"].waitForExistence(timeout: 5))
        app.typeText("Dom")
        let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Berliner Dom'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "tour-12-umgebung-ort")

        app.buttons["Kartenmitte"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "nearby.row").firstMatch.waitForExistence(timeout: 10))

        // Mehr und Unterseiten.
        tab("Mehr", in: app).tap()
        XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-13-mehr")

        let pages: [(cell: String, title: String, shot: String)] = [
            ("more.warnings", "", "tour-14-hinweise"),
            ("more.dataStatus", "Datenstand & Speicher", "tour-15-datenstand"),
            ("more.licenses", "Quellen & Lizenzen", "tour-16-lizenzen"),
            ("more.privacy", "Datenschutz", "tour-17-datenschutz"),
            ("more.legal", "Über & Rechtliches", "tour-18-rechtliches"),
        ]
        for page in pages {
            let cell = app.buttons[page.cell].firstMatch
            // Bei großer Schrift liegen untere Einträge außerhalb des Bildschirms.
            for _ in 0..<8 where !(cell.exists && cell.isHittable) { app.swipeUp() }
            cell.tap()
            if !page.title.isEmpty {
                XCTAssertTrue(app.navigationBars[page.title].waitForExistence(timeout: 5), "\(page.title) öffnet nicht")
            }
            attachScreenshot(of: app, named: page.shot)
            if page.cell == "more.licenses" || page.cell == "more.privacy" {
                app.swipeUp()
                attachScreenshot(of: app, named: page.shot + "-unten")
            }
            if page.cell == "more.privacy" {
                let reset = app.buttons["privacy.reset"]
                for _ in 0..<8 where !(reset.exists && reset.isHittable) { app.swipeUp() }
                reset.tap()
                let confirm = app.buttons["Zurücksetzen"]
                XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Bestätigung fehlt")
                attachScreenshot(of: app, named: "tour-17-datenschutz-reset")
                dismissConfirmationPopover(confirmButton: confirm, cancelLabel: "Abbrechen", in: app)
            }
            tapBackButton(in: app)
            XCTAssertTrue(app.navigationBars["Mehr"].waitForExistence(timeout: 5))
        }

        let onboarding = app.buttons["more.onboarding"]
        for _ in 0..<8 where !(onboarding.exists && onboarding.isHittable) { app.swipeUp() }
        onboarding.tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-19-einfuehrung-erneut")
    }

    /// Dichter Beispielbestand: bei weitem Zoom Aggregate; Tippen zoomt auf die Zelle.
    /// Der Kartenwert (VoiceOver-Zusammenfassung) zeigt den Zustand zuverlässiger als MapKits
    /// Annotationselemente, die nach Zoomwechseln teils veraltet im Baum bleiben.
    @MainActor
    func testAggregatesAtWideZoom() throws {
        let app = makeApp(["-LBFixtureMode", "-LBFixtureDense"])
        app.launch()
        completeOnboarding(app)

        // Der Start zoomt auf den (festen) Standort; erst auf die stabile Karte warten,
        // dann für die Gesamtansicht herauszoomen.
        let isNonStandardZoomViewport = Int(app.frame.width.rounded()) != 402 || Int(app.frame.height.rounded()) != 874
        XCTAssertTrue(app.buttons["map.attribution"].waitForExistence(timeout: 10))
        let map = app.otherElements["map.view"].firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        let loaded = NSPredicate(format: "value CONTAINS 'Kamera' OR value CONTAINS 'zusammengefasst'")
        _ = waitFor(map, loaded, timeout: 10)

        let aggregated = NSPredicate(format: "value CONTAINS 'zusammengefasst'")
        for _ in 0..<6 {
            if map.exists, aggregated.evaluate(with: map) { break }
            if map.exists {
                map.pinch(withScale: 0.35, velocity: -2.5)
            }
            _ = waitFor(map, aggregated, timeout: 3)
        }
        let reachedAggregates = map.exists && waitFor(map, aggregated, timeout: 5)
        expectKnownIssue(
            "OFFEN-07: XCUITest-Pinch-Zoom auf MKMapView ist auf Nicht-Standard-Bildschirmformaten im Simulator unzuverlässig",
            when: isNonStandardZoomViewport
        ) {
            XCTAssertTrue(reachedAggregates, "Keine Aggregate bei weitem Zoom: \(String(describing: map.exists ? map.value : nil))")
        }
        guard reachedAggregates else { return }
        XCTAssertTrue(mapFeature(in: app, labelPrefix: "Bereich mit").waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "tour-20-aggregate")

        // Aggregat nahe der Bildmitte (außerhalb der Bedienelemente und der Duo-Seitenleiste) antippen
        // → Zoom auf die Zelle. Enthält die Zelle noch mehr als die Aggregationsschwelle, erscheinen
        // feinere Aggregate; dann erneut tippen.
        let single = NSPredicate(format: "value CONTAINS 'auf der Karte' AND NOT (value CONTAINS 'zusammengefasst')")
        let mid = CGPoint(x: app.frame.midX, y: app.frame.midY)
        let safeRect = CGRect(
            x: app.frame.width * 0.12,
            y: app.frame.height * 0.22,
            width: app.frame.width * 0.66,
            height: app.frame.height * 0.50
        )
        var triedTargets: [CGPoint] = []
        for attempt in 0..<6 {
            if attempt > 0, map.exists, waitFor(map, single, timeout: 8) { break }
            // Erst warten, bis die Karte ausgerollt ist (sonst stoppt der Tipp nur die Bewegung).
            Thread.sleep(forTimeInterval: 3)
            // Ist der Pinch durch Trägheit bis auf ein einziges Gesamt-Aggregat ausgerollt,
            // zuerst eine Stufe hineinzoomen, damit einzelne Bereiche mit engeren Bounds vorliegen.
            if map.exists, let value = map.value as? String, value.contains("in einem Bereich zusammengefasst") {
                map.pinch(withScale: 2.0, velocity: 2)
                triedTargets.removeAll()
                continue
            }
            let frames = aggregateFrames(in: try app.snapshot())
            let unobstructed = frames.filter { safeRect.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            let pool = unobstructed.isEmpty ? frames : unobstructed
            // Veraltete MapKit-Knoten bleiben teils an derselben Koordinate stehen: nicht mehrfach tippen.
            let fresh = pool.filter { frame in
                !triedTargets.contains { hypot($0.x - frame.midX, $0.y - frame.midY) < 12 }
            }
            let candidates = fresh.isEmpty ? pool : fresh
            guard let target = candidates.min(by: {
                hypot($0.midX - mid.x, $0.midY - mid.y) < hypot($1.midX - mid.x, $1.midY - mid.y)
            }) else { break }
            let point = CGPoint(x: target.midX, y: target.midY)
            triedTargets.append(point)
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        }
        // Großzügig: Unter Last (Gesamtlauf) kam der Zielzustand mehrfach knapp nach 10 s.
        expectKnownIssue(
            "OFFEN-07: XCUITest-Zoom auf Aggregate ist auf Nicht-Standard-Bildschirmformaten im Simulator unzuverlässig",
            when: isNonStandardZoomViewport
        ) {
            XCTAssertTrue(map.exists && waitFor(map, single, timeout: 25), "Tippen auf Aggregate zoomt nicht bis zu Einzelkameras: \(String(describing: map.exists ? map.value : nil))")
        }
        attachScreenshot(of: app, named: "tour-21-aggregat-zoom")
    }

    @MainActor
    private func aggregateFrames(in snapshot: any XCUIElementSnapshot) -> [CGRect] {
        let own = snapshot.identifier == "VKPointFeature" && snapshot.label.hasPrefix("Bereich mit") ? [snapshot.frame] : []
        return own + snapshot.children.flatMap { aggregateFrames(in: $0) }
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, _ predicate: NSPredicate, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    @MainActor
    private func mapFeature(in app: XCUIApplication, labelPrefix: String) -> XCUIElement {
        app.otherElements
            .matching(NSPredicate(format: "identifier == 'VKPointFeature' AND label BEGINSWITH %@", labelPrefix))
            .firstMatch
    }
}
