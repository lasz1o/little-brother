import Foundation
import LBData
import LBDomain
import Observation
import OSLog

/// Meldeablauf als anonyme OSM-Note:
/// „Kamera fehlt?“: Position (GPS) → ggf. „Ist es diese?“ → Formular → Vorschau mit Einwilligung → gesendet.
/// „Problem mit dieser Kamera“: Formular → Vorschau mit Einwilligung → gesendet.
/// Eingaben bleiben bei Fehlern erhalten; es gibt keine Warteschlange und keine automatische Wiederholung.
@MainActor
@Observable
public final class CameraReportModel {
    public enum Mode: Equatable, Sendable {
        case missing
        case problem(Camera)
    }

    public enum Step: Equatable, Sendable {
        /// Warten auf einen frischen, genauen Fix (nur „Kamera fehlt?“).
        case position
        /// Bekannte Kameras im Umkreis von 15 m: „Ist es diese?“
        case duplicateCheck([CameraDistance])
        /// Nutzer hat eine bekannte Kamera bestätigt; keine Meldung.
        case alreadyKnown
        case form
        case preview
        case sent(OSMNoteReceipt)
    }

    public enum PositionState: Equatable, Sendable {
        case idle
        /// Noch nicht gefragt; die Oberfläche erklärt vor der Systemabfrage.
        case needsPermission
        case denied
        /// Nur ungefährer Standort erlaubt; eine Meldung braucht den genauen.
        case approximateOnly
        /// `accuracy` des letzten Fixes; `isTakingLong` nach einiger Zeit ohne brauchbaren Fix.
        case waiting(accuracy: Double?, isTakingLong: Bool)
        case acquired(LocationFix)
    }

    public enum Failure: Equatable, Sendable {
        case dailyLimitReached
        case submission(OSMNoteError)
    }

    public let mode: Mode
    public private(set) var step: Step
    public private(set) var position: PositionState = .idle

    // Formular
    public var monitoredArea: MonitoredArea = .unknown
    public var cameraType: CameraType = .unknown
    public var mount: MountType = .unknown
    public private(set) var directionDegrees: Int?
    public var problemKind: CameraProblemReport.Kind = .removed
    public var descriptionText = ""

    // Kompass
    public private(set) var liveHeading: CompassHeading?
    public private(set) var isCompassActive = false

    // Vorschau und Versand
    public var hasConsented = false
    public private(set) var isSending = false
    public private(set) var failure: Failure?

    @ObservationIgnored private let platform: CameraReportPlatform
    @ObservationIgnored private let takingLongAfter: Duration
    @ObservationIgnored private var locatingTask: Task<Void, Never>?
    @ObservationIgnored private var takingLongTask: Task<Void, Never>?
    @ObservationIgnored private var compassTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "app.littlebrother", category: "report")

    public init(mode: Mode, platform: CameraReportPlatform, takingLongAfter: Duration = .seconds(20)) {
        self.mode = mode
        self.platform = platform
        self.takingLongAfter = takingLongAfter
        switch mode {
        case .missing: step = .position
        case .problem: step = .form
        }
    }

    /// Mögliche Formularwerte; „weiß nicht“ (`.unknown`) zuletzt.
    public static let cameraTypeOptions: [CameraType] = [.fixed, .dome, .panning, .unknown]
    public static let mountOptions: [MountType] = [.wall, .pole, .ceiling, .unknown]
    public static let areaOptions: [MonitoredArea] = [.publicSpace, .unknown]

    public var apiHost: String { platform.apiHost }
    public var isCompassAvailable: Bool { platform.compass.isCompassAvailable }
    public var remainingReportsToday: Int { platform.quota.remaining(now: platform.clock.now) }

    public var acquiredFix: LocationFix? {
        if case .acquired(let fix) = position { fix } else { nil }
    }

    /// Normalisierte Länge des Freitexts (so, wie er in der Note steht).
    public var descriptionLength: Int { CameraReportPolicy.normalizedDescription(descriptionText).count }

    public var report: CameraReport? {
        switch mode {
        case .missing:
            guard let fix = acquiredFix else { return nil }
            return .missing(
                MissingCameraReport(
                    position: fix,
                    area: monitoredArea,
                    type: cameraType,
                    mount: mount,
                    directionDegrees: directionDegrees,
                    description: descriptionText
                )
            )
        case .problem(let camera):
            return .problem(CameraProblemReport(camera: camera, kind: problemKind, description: descriptionText))
        }
    }

    public var issues: [CameraReportIssue] { report?.issues ?? [.invalidPosition] }
    public var canShowPreview: Bool { report?.isValid ?? false }
    public var noteDraft: OSMNoteDraft? { report?.noteDraft }

    public var canSend: Bool {
        step == .preview && hasConsented && !isSending && noteDraft != nil && remainingReportsToday > 0
    }

    // MARK: Ablauf

    /// Beim Erscheinen: „Kamera fehlt?“ beginnt mit der Standortbestimmung.
    public func start() {
        guard mode == .missing, step == .position, locatingTask == nil else { return }
        startLocating()
    }

    /// Erklärung gelesen: „Beim Verwenden“ anfragen, danach orten.
    public func requestLocationAccess() async {
        _ = await platform.location.requestWhenInUse()
        startLocating()
    }

    /// Position neu bestimmen (z. B. nach Ortswechsel); Formularangaben bleiben erhalten.
    public func relocate() {
        guard mode == .missing else { return }
        step = .position
        hasConsented = false
        failure = nil
        startLocating()
    }

    public func confirmDuplicate() {
        step = .alreadyKnown
    }

    public func rejectDuplicate() {
        step = .form
    }

    public func showPreview() {
        guard canShowPreview else { return }
        stopCompass()
        hasConsented = false
        failure = remainingReportsToday > 0 ? nil : .dailyLimitReached
        step = .preview
    }

    /// Zurück zum Formular; die Einwilligung gilt nur für den gezeigten Text.
    public func editForm() {
        guard step == .preview, !isSending else { return }
        hasConsented = false
        failure = nil
        step = .form
    }

    /// Sendet genau einmal. Bei Fehlern bleiben alle Eingaben erhalten; „Erneut versuchen“ ruft
    /// `send()` wieder auf.
    public func send() async {
        guard step == .preview, hasConsented, !isSending, let draft = noteDraft else { return }
        guard remainingReportsToday > 0 else {
            failure = .dailyLimitReached
            return
        }
        isSending = true
        failure = nil
        defer { isSending = false }
        do {
            let receipt = try await platform.submitter.submit(draft)
            platform.quota.recordSubmission(now: platform.clock.now)
            step = .sent(receipt)
        } catch {
            logger.notice("Meldung nicht gesendet: \(String(describing: error), privacy: .public)")
            failure = .submission(error)
        }
    }

    /// Beim Schließen: Standort- und Kompassupdates beenden.
    public func stop() {
        locatingTask?.cancel()
        locatingTask = nil
        takingLongTask?.cancel()
        takingLongTask = nil
        stopCompass()
    }

    // MARK: Kompass

    public func startCompass() {
        guard isCompassAvailable, compassTask == nil else { return }
        isCompassActive = true
        let headings = platform.compass.headings()
        compassTask = Task { [weak self] in
            for await heading in headings {
                guard let self, !Task.isCancelled else { return }
                self.liveHeading = heading
            }
        }
    }

    /// Übernimmt den aktuellen Kompasswert als Blickrichtung.
    public func captureDirection() {
        guard let heading = liveHeading else { return }
        directionDegrees = CameraReportPolicy.normalizedDirection(heading.degrees)
        stopCompass()
    }

    public func clearDirection() {
        directionDegrees = nil
    }

    public func stopCompass() {
        compassTask?.cancel()
        compassTask = nil
        isCompassActive = false
        liveHeading = nil
    }

    // MARK: Standort

    private func startLocating() {
        locatingTask?.cancel()
        takingLongTask?.cancel()
        let access = platform.location.access
        switch access.authorization {
        case .notDetermined:
            position = .needsPermission
            locatingTask = nil
            return
        case .denied, .restricted:
            position = .denied
            locatingTask = nil
            return
        case .whenInUse, .always:
            break
        }
        position = .waiting(accuracy: nil, isTakingLong: false)
        let updates = platform.location.reportUpdates()
        let takingLongAfter = takingLongAfter
        locatingTask = Task { [weak self] in
            let started = ContinuousClock.now
            for await update in updates {
                guard let self, !Task.isCancelled else { return }
                let isTakingLong = ContinuousClock.now - started >= takingLongAfter
                if update.conditions.revokesAuthorization {
                    self.position = .denied
                    return
                }
                guard let fix = update.fix else {
                    self.position = .waiting(accuracy: nil, isTakingLong: isTakingLong)
                    continue
                }
                if CameraReportPolicy.assess(fix, now: self.platform.clock.now) == .usable {
                    self.position = .acquired(fix)
                    await self.checkForKnownCameras(near: fix)
                    return
                }
                if update.conditions.contains(.accuracyLimited) || !self.platform.location.access.isFullAccuracy {
                    self.position = .approximateOnly
                } else {
                    self.position = .waiting(accuracy: fix.horizontalAccuracy, isTakingLong: isTakingLong)
                }
            }
        }
        // Ohne neues Update (z. B. drinnen) trotzdem nach einer Weile den Hinweis zeigen.
        takingLongTask = Task { [weak self] in
            try? await Task.sleep(for: takingLongAfter)
            guard !Task.isCancelled, let self, case .waiting(let accuracy, false) = self.position else { return }
            self.position = .waiting(accuracy: accuracy, isTakingLong: true)
        }
    }

    private func checkForKnownCameras(near fix: LocationFix) async {
        do {
            let nearby = try await platform.cameras.cameras(
                near: fix.coordinate,
                radiusMeters: CameraReportPolicy.duplicateRadiusMeters,
                filter: .default,
                limit: 5
            )
            step = nearby.isEmpty ? .form : .duplicateCheck(nearby)
        } catch {
            // Ohne Abgleich trotzdem melden lassen; Freiwillige prüfen ohnehin.
            logger.error("Abgleich mit bekannten Kameras fehlgeschlagen: \(String(describing: type(of: error)), privacy: .public)")
            step = .form
        }
    }
}
