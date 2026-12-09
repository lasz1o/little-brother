import XCTest

final class LaunchSmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFixtureLaunchShowsOnboarding() {
        let app = launchFixtureApp()
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 20))
    }

    /// Echter Start ohne Fixtures: Der Seed-Pack im Bundle wird geprüft und installiert; der Start
    /// endet in Einführung oder Tabs, nie in der Fehleransicht.
    @MainActor
    func testLiveLaunchInstallsSeedPack() {
        let app = makeApp()
        app.launch()
        XCTAssertEqual(app.state, .runningForeground)
        let failure = app.descendants(matching: .any)["launch.failure"]
        let outcomes = [app.buttons["onboarding.next"], tab("Karte", in: app)]
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !outcomes.contains(where: \.exists), !failure.exists {
            _ = app.wait(for: .runningForeground, timeout: 0.5)
        }
        attachScreenshot(of: app, named: "00-live-launch")
        XCTAssertFalse(failure.exists, "Seed-Pack wurde nicht installiert (Fehleransicht)")
        XCTAssertTrue(outcomes.contains(where: \.exists), "Bootstrap endet in keinem bekannten Zustand")
    }

    /// Startanimation „Blick“: erscheint beim Kaltstart, endet von selbst und gibt die Einführung frei.
    @MainActor
    func testSplashAppearsAndEndsByItself() {
        let app = makeApp(["-LBFixtureMode", "-LBShowSplash"])
        app.launch()
        let splash = app.descendants(matching: .any)["splash"]
        XCTAssertTrue(splash.waitForExistence(timeout: 20), "Startanimation erscheint nicht")
        attachScreenshot(of: app, named: "00-splash")
        let ended = splash.waitForNonExistence(timeout: 10)
        attachScreenshot(of: app, named: "00-nach-splash")
        XCTAssertTrue(ended, "Startanimation endet nicht")
        XCTAssertTrue(app.buttons["onboarding.next"].isHittable, "Einführung nach der Startanimation nicht bedienbar")
    }

    /// Antippen überspringt die Startanimation.
    @MainActor
    func testSplashCanBeSkippedByTapping() {
        let app = makeApp(["-LBFixtureMode", "-LBShowSplash"])
        app.launch()
        let splash = app.descendants(matching: .any)["splash"]
        XCTAssertTrue(splash.waitForExistence(timeout: 20))
        splash.tap()
        XCTAssertTrue(app.buttons["onboarding.next"].waitForExistence(timeout: 3), "Antippen überspringt nicht")
    }

    /// Englische Oberfläche: Einführung und Tab-Titel sind übersetzt.
    @MainActor
    func testEnglishLocalization() {
        let app = launchFixtureApp(language: "en")
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 20))
        next.tap()
        next.tap()
        app.buttons["onboarding.finish"].tap()
        XCTAssertTrue(tab("Map", in: app).waitForExistence(timeout: 10), "Tab „Map“ fehlt")
        XCTAssertTrue(tab("Nearby", in: app).exists, "Tab „Nearby“ fehlt")
        XCTAssertTrue(tab("Glasses", in: app).exists, "Tab „Glasses“ fehlt")
        XCTAssertTrue(tab("More", in: app).exists, "Tab „More“ fehlt")
        attachScreenshot(of: app, named: "00-english")
    }
}
