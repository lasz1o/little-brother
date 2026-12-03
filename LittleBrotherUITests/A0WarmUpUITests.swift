import XCTest

/// Läuft als erster UI-Test (alphabetisch vor allen anderen Klassen) und prüft, dass die App nach der
/// Installation überhaupt startet. Das eigentliche Abwarten der Installation übernimmt
/// `UITestWarmUp` in `makeApp` für jeden Testprozess, auch bei gezielten Läufen mit `-only-testing`.
final class A0WarmUpUITests: XCTestCase {
    @MainActor
    func testAppIsInstalledAndLaunches() {
        let app = makeApp(["-LBFixtureMode"])
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60), "App startet nach der Installation nicht")
        _ = app.buttons["onboarding.next"].waitForExistence(timeout: 20)
        app.terminate()
    }
}
