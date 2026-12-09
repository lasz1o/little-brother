#if DEBUG
import Foundation
import LBAppCore
import LBDomain

enum FixtureGlassesScenario: String {
    case none
    case meta
    case definite
    case multi
    case uncertain
    case bluetoothOff
    case denied
    case notDetermined
}

/// Deterministischer BLE-Fixture-Scanner für UI-Tests und Screenshots.
final class FixtureGlassesScanner: GlassesScanning {
    private let scenario: FixtureGlassesScenario
    private(set) var authorization: BluetoothAuthorization
    private(set) var radioState: BluetoothRadioState
    private(set) var recentRawLogs: [RawBLEAdvertisementLog] = []

    var onStateChange: (@MainActor (BluetoothRadioState, BluetoothAuthorization) -> Void)?
    var onAdvertisement: (@MainActor (BLEAdvertisement) -> Void)?

    private var scanTask: Task<Void, Never>?

    init(scenario: FixtureGlassesScenario) {
        self.scenario = scenario
        switch scenario {
        case .denied:
            self.authorization = .denied
            self.radioState = .unauthorized
        case .bluetoothOff:
            self.authorization = .allowed
            self.radioState = .poweredOff
        case .notDetermined:
            self.authorization = .notDetermined
            self.radioState = .unknown
        case .none, .meta, .definite, .multi, .uncertain:
            self.authorization = .allowed
            self.radioState = .poweredOn
        }
    }

    func startScanning() {
        stopScanning()
        if scenario == .denied || scenario == .bluetoothOff {
            onStateChange?(radioState, authorization)
            return
        }
        if scenario == .notDetermined {
            authorization = .allowed
            radioState = .poweredOn
            onStateChange?(radioState, authorization)
        }

        let chosenScenario = scenario
        scanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.emitBurst(for: chosenScenario)

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self?.emitBurst(for: chosenScenario)
            }
        }
    }

    func stopScanning() {
        scanTask?.cancel()
        scanTask = nil
    }

    func clearRawLogs() {
        recentRawLogs.removeAll()
    }

    private func emitBurst(for scenario: FixtureGlassesScenario) {
        let now = Date()
        switch scenario {
        case .none, .notDetermined:
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(1),
                    receivedAt: now,
                    rssi: -71,
                    companyID: 0x004C,
                    manufacturerPayload: Data([0x10, 0x05, 0x01])
                ),
                summary: "Unbekanntes Gerät (0x004C)"
            )
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(2),
                    receivedAt: now,
                    rssi: -79,
                    companyID: 0x0075,
                    serviceUUIDs: ["FE9F"]
                ),
                summary: "Unbekanntes Gerät (0x0075)"
            )
        case .meta:
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(10),
                    receivedAt: now,
                    rssi: -68,
                    companyID: 0x01AB,
                    manufacturerPayload: Data([0x02, 0x01, 0x02, 0x10, 0x27, 0x16, 0xE4]),
                    serviceUUIDs: ["FD5F"],
                    localName: nil
                ),
                summary: "0x01AB + FD5F (Meta-Umfeld)"
            )
            // Quest 3 muss in der UI komplett unterdrückt werden.
            emit(
                BLEAdvertisement.parseRawADVPayload(
                    Data([0x02, 0x01, 0x02, 0x08, 0x09, 0x51, 0x75, 0x65, 0x73, 0x74, 0x20, 0x33, 0x03, 0x03, 0xB8, 0xFE]),
                    peripheralID: Self.stableID(11),
                    receivedAt: now,
                    rssi: -59
                ),
                summary: "Quest 3 (ausgeschlossen)"
            )
        case .definite:
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(20),
                    receivedAt: now,
                    rssi: -58,
                    serviceUUIDs: ["7A230001-5475-A6A4-654C-8431F6AD49C4"],
                    localName: "Frame 4A"
                ),
                summary: "Frame 4A (eindeutig)"
            )
        case .multi:
            // Eindeutiger Treffer in unmittelbarer Nähe
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(20),
                    receivedAt: now,
                    rssi: -56,
                    serviceUUIDs: ["7A230001-5475-A6A4-654C-8431F6AD49C4"],
                    localName: "Frame 4A"
                ),
                summary: "Frame 4A (eindeutig)"
            )
            // Zwei verschiedene Meta-Geräte -> werden in eine Meta-Familienkarte gebündelt
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(10),
                    receivedAt: now,
                    rssi: -68,
                    companyID: 0x01AB,
                    manufacturerPayload: Data([0x02, 0x01, 0x02, 0x10, 0x27, 0x16, 0xE4]),
                    serviceUUIDs: ["FD5F"],
                    localName: nil
                ),
                summary: "0x01AB + FD5F (Meta-Gerät 1)"
            )
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(12),
                    receivedAt: now,
                    rssi: -71,
                    companyID: 0x01AB,
                    manufacturerPayload: Data([0x01, 0x04, 0x09]),
                    localName: "Oakley Meta 099H"
                ),
                summary: "Oakley Meta 099H (Meta-Gerät 2)"
            )
            // Dritte Herstellerfamilie weiter weg
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(40),
                    receivedAt: now,
                    rssi: -81,
                    companyID: 0x03C2,
                    serviceUUIDs: ["FE45"]
                ),
                summary: "0x03C2 + FE45 (Snap Spectacles)"
            )
            // Ausgeschlossenes Quest 3 + normales unbekanntes Gerät im Hintergrund
            emit(
                BLEAdvertisement.parseRawADVPayload(
                    Data([0x02, 0x01, 0x02, 0x08, 0x09, 0x51, 0x75, 0x65, 0x73, 0x74, 0x20, 0x33, 0x03, 0x03, 0xB8, 0xFE]),
                    peripheralID: Self.stableID(11),
                    receivedAt: now,
                    rssi: -59
                ),
                summary: "Quest 3 (ausgeschlossen)"
            )
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(1),
                    receivedAt: now,
                    rssi: -70,
                    companyID: 0x004C,
                    manufacturerPayload: Data([0x10, 0x05, 0x01])
                ),
                summary: "Unbekanntes Gerät (0x004C)"
            )
        case .uncertain:
            emit(
                BLEAdvertisement(
                    peripheralID: Self.stableID(30),
                    receivedAt: now,
                    rssi: -72,
                    companyID: 0x058E
                ),
                summary: "0x058E (unsicher)"
            )
        case .bluetoothOff, .denied:
            break
        }
    }

    private func emit(_ ad: BLEAdvertisement, summary: String) {
        recentRawLogs.insert(
            RawBLEAdvertisementLog(
                receivedAt: ad.receivedAt,
                companyIDHex: ad.companyID.map(BLEHex.formatCompanyID),
                payloadHex: ad.manufacturerPayload.map(BLEHex.formatData),
                serviceUUIDs: ad.serviceUUIDs,
                rssi: ad.rssi,
                outcomeSummary: summary
            ),
            at: 0
        )
        if recentRawLogs.count > 50 {
            recentRawLogs.removeLast(recentRawLogs.count - 50)
        }
        onAdvertisement?(ad)
    }

    private static func stableID(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "AAAAAAAA-0000-4000-8000-%012d", number))!
    }
}
#endif
