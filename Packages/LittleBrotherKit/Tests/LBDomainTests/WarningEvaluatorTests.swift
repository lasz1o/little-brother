import Foundation
import Testing
@testable import LBDomain

@Suite("WarningEvaluator")
struct WarningEvaluatorTests {
    let now = Fixtures.date(hour: 12, minute: 0)
    let origin = Fixtures.berlin

    private func evaluate(
        fix: LocationFix? = nil,
        candidates: [Camera],
        settings: WarningSettings = WarningSettings(),
        trigger: WarningTrigger = .session,
        cooldowns: CooldownState = CooldownState(),
        now: Date? = nil
    ) -> WarningEvaluation {
        WarningEvaluator.evaluate(
            fix: fix ?? Fixtures.fix(at: origin, timestamp: now ?? self.now),
            candidates: candidates,
            settings: settings,
            trigger: trigger,
            cooldowns: cooldowns,
            now: now ?? self.now,
            calendar: Fixtures.berlinCalendar
        )
    }

    private func hitIDs(_ evaluation: WarningEvaluation) -> [CameraID] {
        guard case .alert(let alert) = evaluation else { return [] }
        return alert.hits.map(\.camera.id)
    }

    // MARK: Fix-Bewertung

    @Test func invalidFixesAreRejected() {
        let radius = 100.0
        let invalidCoordinate = LocationFix(
            coordinate: Coordinate(latitude: 91, longitude: 0), horizontalAccuracy: 5, timestamp: now)
        let negativeAccuracy = LocationFix(coordinate: origin, horizontalAccuracy: -1, timestamp: now)
        let nanAccuracy = LocationFix(coordinate: origin, horizontalAccuracy: .nan, timestamp: now)
        let infiniteAccuracy = LocationFix(coordinate: origin, horizontalAccuracy: .infinity, timestamp: now)
        for fix in [invalidCoordinate, negativeAccuracy, nanAccuracy, infiniteAccuracy] {
            #expect(WarningEvaluator.assess(fix, radiusMeters: radius, now: now) == .invalid)
        }
    }

    @Test func fixAgeBoundaries() {
        let at30 = Fixtures.fix(at: origin, timestamp: now.addingTimeInterval(-30))
        let at31 = Fixtures.fix(at: origin, timestamp: now.addingTimeInterval(-30.5))
        #expect(WarningEvaluator.assess(at30, radiusMeters: 100, now: now) == .usable)
        #expect(WarningEvaluator.assess(at31, radiusMeters: 100, now: now) == .stale)
    }

    @Test func futureFixBoundaries() {
        let in5 = Fixtures.fix(at: origin, timestamp: now.addingTimeInterval(5))
        let in6 = Fixtures.fix(at: origin, timestamp: now.addingTimeInterval(5.5))
        #expect(WarningEvaluator.assess(in5, radiusMeters: 100, now: now) == .usable)
        #expect(WarningEvaluator.assess(in6, radiusMeters: 100, now: now) == .inFuture)
    }

    @Test func accuracyMustBeAtLeastMinOf100AndRadius() {
        let at50 = Fixtures.fix(at: origin, accuracy: 50, timestamp: now)
        let at51 = Fixtures.fix(at: origin, accuracy: 51, timestamp: now)
        #expect(WarningEvaluator.assess(at50, radiusMeters: 50, now: now) == .usable)
        #expect(WarningEvaluator.assess(at51, radiusMeters: 50, now: now) == .tooInaccurate(accuracy: 51, required: 50))
        let at100 = Fixtures.fix(at: origin, accuracy: 100, timestamp: now)
        let at101 = Fixtures.fix(at: origin, accuracy: 101, timestamp: now)
        #expect(WarningEvaluator.assess(at100, radiusMeters: 500, now: now) == .usable)
        #expect(WarningEvaluator.assess(at101, radiusMeters: 500, now: now) == .tooInaccurate(accuracy: 101, required: 100))
    }

    @Test func unusableFixStopsEvaluationBeforeDistanceDecision() {
        let camera = Fixtures.camera(1, at: origin)
        let stale = Fixtures.fix(at: origin, timestamp: now.addingTimeInterval(-60))
        #expect(evaluate(fix: stale, candidates: [camera]) == .unusableFix(.stale))
        let coarse = Fixtures.fix(at: origin, accuracy: 150, timestamp: now)
        #expect(evaluate(fix: coarse, candidates: [camera]) == .unusableFix(.tooInaccurate(accuracy: 150, required: 100)))
    }

    @Test func candidateSearchRadiusAddsAccuracyOnly() {
        let settings = WarningSettings(radius: .m200)
        let fix = Fixtures.fix(at: origin, accuracy: 35, timestamp: now)
        #expect(WarningEvaluator.candidateSearchRadius(for: fix, settings: settings) == 235)
        let invalid = Fixtures.fix(at: origin, accuracy: -1, timestamp: now)
        #expect(WarningEvaluator.candidateSearchRadius(for: invalid, settings: settings) == 200)
    }

    // MARK: Radius und Kandidaten

    @Test func radiusBoundaryIsInclusive() {
        let inside = Fixtures.camera(1, at: Fixtures.offset(origin, north: 99.5))
        let outside = Fixtures.camera(2, at: Fixtures.offset(origin, north: 100.5))
        #expect(GeoMath.distance(origin, inside.coordinate) <= 100)
        #expect(GeoMath.distance(origin, outside.coordinate) > 100)
        #expect(hitIDs(evaluate(candidates: [inside, outside])) == [inside.id])
    }

    @Test func candidatesOutsideRadiusButInsideSearchRadiusDoNotAlert() {
        // Der Kandidatenradius (Radius + Genauigkeit) liefert Kameras, die exakt geprüft werden.
        let fix = Fixtures.fix(at: origin, accuracy: 40, timestamp: now)
        let candidate = Fixtures.camera(1, at: Fixtures.offset(origin, east: 130))
        #expect(evaluate(fix: fix, candidates: [candidate]) == .noHits)
    }

    @Test func duplicatesAreMergedAndHitsSortedByDistanceThenID() {
        let far = Fixtures.camera(3, at: Fixtures.offset(origin, north: 80))
        let nearA = Fixtures.camera(2, at: Fixtures.offset(origin, north: 20))
        let nearB = Fixtures.camera(1, at: Fixtures.offset(origin, north: 20))
        let result = evaluate(candidates: [far, nearA, far, nearB, nearA])
        #expect(hitIDs(result) == [nearB.id, nearA.id, far.id])
        if case .alert(let alert) = result {
            #expect(alert.nearest?.camera.id == nearB.id)
            #expect(alert.createdAt == now)
        }
    }

    // MARK: Status, Kategorien, Filter

    @Test(arguments: [CameraStatus.unknown, .stale, .disputed, .removed])
    func uncertainStatusesNeverAlert(status: CameraStatus) {
        let settings = WarningSettings(warnableStatuses: Set(CameraStatus.allCases))
        let camera = Fixtures.camera(1, at: origin, status: status)
        #expect(evaluate(candidates: [camera], settings: settings) == .noHits)
    }

    @Test func warnableStatusesNarrowTheDefault() {
        let settings = WarningSettings(warnableStatuses: [.verified])
        let imported = Fixtures.camera(1, at: origin, status: .imported)
        let verified = Fixtures.camera(2, at: origin, status: .verified)
        #expect(hitIDs(evaluate(candidates: [imported, verified], settings: settings)) == [verified.id])
    }

    @Test func trafficAndALPRAreExcludedByPolicy() {
        let traffic = Fixtures.camera(1, at: origin, zone: .traffic)
        let alpr = Fixtures.camera(2, at: origin, alpr: .yes)
        let town = Fixtures.camera(3, at: Fixtures.offset(origin, north: 10))
        // Auch ein Filter, der ALPR ausdrücklich einschließt, hebt den Ausschluss nicht auf.
        let settings = WarningSettings(filter: CameraFilter(alprMode: .only))
        #expect(evaluate(candidates: [traffic, alpr], settings: settings) == .noHits)
        #expect(hitIDs(evaluate(candidates: [traffic, alpr, town])) == [town.id])
    }

    @Test func settingsFilterApplies() {
        let settings = WarningSettings(filter: CameraFilter(excludedTypes: [.dome]))
        let dome = Fixtures.camera(1, at: origin, type: .dome)
        let fixed = Fixtures.camera(2, at: origin, type: .fixed)
        #expect(hitIDs(evaluate(candidates: [dome, fixed], settings: settings)) == [fixed.id])
    }

    // MARK: Schalter und Ruhezeiten

    @Test func disabledSettingsAbort() {
        let camera = Fixtures.camera(1, at: origin)
        #expect(evaluate(candidates: [camera], settings: WarningSettings(isEnabled: false)) == .disabled)
        #expect(evaluate(candidates: [camera], settings: WarningSettings(passiveMonitoringEnabled: false), trigger: .passive) == .disabled)
        #expect(
            evaluate(
                candidates: [camera],
                settings: WarningSettings(isEnabled: false, passiveMonitoringEnabled: true),
                trigger: .passive
            ) == .disabled
        )
    }

    @Test func quietHoursSpanMidnightForPassiveMonitoring() {
        let settings = WarningSettings(
            passiveMonitoringEnabled: true,
            quietHours: QuietHours(startMinute: 22 * 60, endMinute: 6 * 60)
        )
        let camera = Fixtures.camera(1, at: origin)
        func result(_ hour: Int, _ minute: Int) -> WarningEvaluation {
            let date = Fixtures.date(hour: hour, minute: minute)
            return evaluate(
                fix: Fixtures.fix(at: origin, timestamp: date),
                candidates: [camera],
                settings: settings,
                trigger: .passive,
                now: date
            )
        }
        #expect(result(23, 30) == .quietHours)
        #expect(result(0, 0) == .quietHours)
        #expect(result(5, 59) == .quietHours)
        #expect(result(22, 0) == .quietHours)
        #expect(hitIDs(result(6, 0)) == [camera.id])
        #expect(hitIDs(result(21, 59)) == [camera.id])
    }

    @Test func quietHoursDoNotSuppressAnExplicitSession() {
        let settings = WarningSettings(quietHours: QuietHours(startMinute: 22 * 60, endMinute: 6 * 60))
        let date = Fixtures.date(hour: 23, minute: 0)
        let camera = Fixtures.camera(1, at: origin)
        let result = evaluate(
            fix: Fixtures.fix(at: origin, timestamp: date),
            candidates: [camera],
            settings: settings,
            trigger: .session,
            now: date
        )
        #expect(hitIDs(result) == [camera.id])
    }

    @Test func quietHoursNormalizeAndTreatEqualBoundsAsNone() {
        #expect(QuietHours(startMinute: -60, endMinute: 1500).startMinute == 23 * 60)
        #expect(QuietHours(startMinute: -60, endMinute: 1500).endMinute == 60)
        let none = QuietHours(startMinute: 600, endMinute: 600)
        #expect(!none.contains(Fixtures.date(hour: 10, minute: 0), calendar: Fixtures.berlinCalendar))
        let daytime = QuietHours(startMinute: 9 * 60, endMinute: 17 * 60)
        #expect(daytime.contains(Fixtures.date(hour: 9, minute: 0), calendar: Fixtures.berlinCalendar))
        #expect(!daytime.contains(Fixtures.date(hour: 17, minute: 0), calendar: Fixtures.berlinCalendar))
    }

    // MARK: Cooldown und Drosselung

    @Test func cooldownSuppressesOnlyAffectedCameras() {
        let first = Fixtures.camera(1, at: origin)
        let second = Fixtures.camera(2, at: Fixtures.offset(origin, north: 30))
        let cooling = CooldownState(expiries: [first.id: now.addingTimeInterval(600)])
        #expect(hitIDs(evaluate(candidates: [first, second], cooldowns: cooling)) == [second.id])
        #expect(evaluate(candidates: [first], cooldowns: cooling) == .coolingDown)
        let expired = CooldownState(expiries: [first.id: now])
        #expect(hitIDs(evaluate(candidates: [first], cooldowns: expired)) == [first.id])
    }

    @Test func globalThrottleIsSixtySeconds() {
        let camera = Fixtures.camera(1, at: origin)
        let recent = CooldownState(lastAlertAt: now.addingTimeInterval(-59))
        guard case .throttled(let hits) = evaluate(candidates: [camera], cooldowns: recent) else {
            Issue.record("Drosselung erwartet")
            return
        }
        #expect(hits.map(\.camera.id) == [camera.id])
        let older = CooldownState(lastAlertAt: now.addingTimeInterval(-60))
        #expect(hitIDs(evaluate(candidates: [camera], cooldowns: older)) == [camera.id])
    }

    @Test func clockSetBackDoesNotBlockHintsForHours() {
        // Letzter Hinweis bzw. Ablauf liegen nach einer zurückgestellten Uhr weit in der Zukunft.
        let camera = Fixtures.camera(1, at: origin)
        let futureAlert = CooldownState(lastAlertAt: now.addingTimeInterval(3 * 3600))
        #expect(hitIDs(evaluate(candidates: [camera], cooldowns: futureAlert)) == [camera.id])
        let futureExpiry = CooldownState(expiries: [camera.id: now.addingTimeInterval(5 * 3600)])
        #expect(hitIDs(evaluate(candidates: [camera], cooldowns: futureExpiry)) == [camera.id])
    }

    @Test func cooldownStateRecordsOnlyIDsAndExpiry() {
        let camera = Fixtures.camera(1, at: origin)
        let alert = WarningAlert(hits: [WarningHit(camera: camera, distanceMeters: 12)], createdAt: now)
        var state = CooldownState()
        state.record(alert, cooldown: WarningCooldown.minutes30.seconds)
        #expect(state.expiries == [camera.id: now.addingTimeInterval(1800)])
        #expect(state.lastAlertAt == now)
        #expect(state.isCoolingDown(camera.id, now: now.addingTimeInterval(1799)))
        #expect(!state.isCoolingDown(camera.id, now: now.addingTimeInterval(1800)))

        state.purgeExpired(now: now.addingTimeInterval(61))
        #expect(state.lastAlertAt == nil)
        #expect(state.expiries.count == 1)
        state.purgeExpired(now: now.addingTimeInterval(1800))
        #expect(state.isEmpty)
    }

    @Test func recordedCooldownIsCappedAtLongestSetting() {
        var state = CooldownState()
        state.record(cameraIDs: [Fixtures.id(1)], at: now, cooldown: 10 * 3600)
        #expect(state.expiries[Fixtures.id(1)] == now.addingTimeInterval(3600))
    }

    @Test func throttledHitsAreNotRecorded() {
        // Die Drosselung liefert Treffer, setzt aber keinen Cooldown: Nach 60 s wird erneut geprüft.
        let camera = Fixtures.camera(1, at: origin)
        let throttled = CooldownState(lastAlertAt: now.addingTimeInterval(-10))
        #expect(!throttled.isCoolingDown(camera.id, now: now))
        guard case .throttled = evaluate(candidates: [camera], cooldowns: throttled) else {
            Issue.record("Drosselung erwartet")
            return
        }
        let later = now.addingTimeInterval(50)
        let result = evaluate(
            fix: Fixtures.fix(at: origin, timestamp: later),
            candidates: [camera],
            cooldowns: throttled,
            now: later
        )
        #expect(hitIDs(result) == [camera.id])
    }
}

@Suite("WarningPolicy")
struct WarningPolicyTests {
    @Test func exclusionReasons() {
        let origin = Fixtures.berlin
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(1, at: origin, zone: .traffic)) == .trafficZone)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(2, at: origin, alpr: .yes)) == .licensePlateRecognition)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(3, at: origin, status: .stale)) == .status)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(4, at: origin, alpr: .unknown)) == nil)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(5, at: origin, zone: .parking)) == nil)
        let nearBlitzer = Fixtures.camera(6, at: origin, zone: .town, hintPolicy: .suppressedNearEnforcement)
        #expect(WarningPolicy.exclusion(for: nearBlitzer) == .nearSpeedEnforcement)
        #expect(nearBlitzer.zone == .town)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(7, at: origin, hintPolicy: .suppressedOther)) == .suppressedByData)
        // Mehrere Gründe: Zone und ALPR werden zuerst genannt, hint_policy kommt hinzu, ersetzt sie aber nicht.
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(8, at: origin, zone: .traffic, hintPolicy: .suppressedNearEnforcement)) == .trafficZone)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(9, at: origin, alpr: .yes, hintPolicy: .suppressedNearEnforcement)) == .licensePlateRecognition)
        #expect(WarningPolicy.exclusion(for: Fixtures.camera(10, at: origin, status: .stale, hintPolicy: .suppressedNearEnforcement)) == .nearSpeedEnforcement)
    }

    @Test func nearSpeedEnforcementIsNeverDisclosed() {
        // Detail und Kurzinfo dürfen nicht verraten, dass ein Blitzer in der Nähe steht.
        let origin = Fixtures.berlin
        let nearBlitzer = Fixtures.camera(1, at: origin, zone: .town, hintPolicy: .suppressedNearEnforcement)
        let otherSuppression = Fixtures.camera(2, at: origin, zone: .town, hintPolicy: .suppressedOther)
        #expect(WarningPolicy.disclosedExclusion(for: nearBlitzer) == .suppressedByData)
        #expect(WarningPolicy.disclosedExclusion(for: nearBlitzer) == WarningPolicy.disclosedExclusion(for: otherSuppression))
        for exclusion in WarningPolicy.Exclusion.allCases {
            #expect(exclusion.disclosed != .nearSpeedEnforcement)
            if exclusion != .nearSpeedEnforcement { #expect(exclusion.disclosed == exclusion) }
        }
        // Gesperrt ist dieselbe Menge wie bei `exclusion(for:)`, nur der genannte Grund ist neutral.
        #expect(WarningPolicy.disclosedExclusion(for: Fixtures.camera(3, at: origin, zone: .traffic, hintPolicy: .suppressedNearEnforcement)) == .trafficZone)
        #expect(WarningPolicy.disclosedExclusion(for: Fixtures.camera(4, at: origin, zone: .town)) == nil)
    }

    @Test func unknownHintPolicyValuesSuppress() {
        // Fail-safe: Ein künftiger, dieser App unbekannter Wert darf nie „allowed“ bedeuten.
        for value in [1, 2, 42, 99, -1, Int.max] {
            let policy = HintPolicy(packValue: value)
            #expect(policy != .allowed)
            #expect(!WarningPolicy.allows(Fixtures.camera(1, at: Fixtures.berlin, hintPolicy: policy)))
        }
        #expect(HintPolicy(packValue: 0) == .allowed)
    }

    @Test func isWarnableCombinesPolicyStatusesAndFilter() {
        let origin = Fixtures.berlin
        let settings = WarningSettings()
        #expect(settings.isWarnable(Fixtures.camera(1, at: origin)))
        #expect(!settings.isWarnable(Fixtures.camera(2, at: origin, zone: .traffic)))
        #expect(!settings.isWarnable(Fixtures.camera(3, at: origin, alpr: .yes)))
        #expect(!settings.isWarnable(Fixtures.camera(4, at: origin, status: .removed)))
        #expect(!settings.isWarnable(Fixtures.camera(5, at: origin, hintPolicy: .suppressedNearEnforcement)))
    }

    @Test func decodingOldSettingsKeepsPolicy() throws {
        // Gespeicherte Einstellungen mit „stale“ als hinweisfähig dürfen die Policy nicht aushebeln.
        let json = #"{"warnableStatuses":[1,2,3,4,5,6,0],"radius":200}"#
        let settings = try JSONDecoder().decode(WarningSettings.self, from: Data(json.utf8))
        #expect(settings.radius == .m200)
        #expect(!settings.isWarnable(Fixtures.camera(1, at: Fixtures.berlin, status: .stale)))
        #expect(settings.isWarnable(Fixtures.camera(2, at: Fixtures.berlin, status: .imported)))
    }

    @Test func warningRadiusCovers50mStepsAndDecodesLegacyValues() throws {
        #expect(WarningRadius.allCases.map(\.rawValue) == [50, 100, 150, 200, 250, 300, 350, 400, 450, 500])
        for legacy in [50, 100, 200, 300, 500] {
            let decoded = try JSONDecoder().decode(WarningSettings.self, from: Data(#"{"radius":\#(legacy)}"#.utf8))
            #expect(decoded.radius.rawValue == legacy)
        }
    }
}
