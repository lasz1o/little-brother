import CoreBluetooth
import Foundation
import LBAppCore
import LBDomain

/// Vordergrund-BLE-Scanner auf Basis von CoreBluetooth.
/// Erzeugt `CBCentralManager` erst beim ersten Scan-Start, nutzt keine State-Restoration und keinen
/// Hintergrundmodus.
final class CoreBluetoothGlassesScanner: NSObject, GlassesScanning, CBCentralManagerDelegate {
    private static let maxDebugLogs = 50

    private var central: CBCentralManager?
    private var wantsToScan = false
    private(set) var recentRawLogs: [RawBLEAdvertisementLog] = []

    var onStateChange: (@MainActor (BluetoothRadioState, BluetoothAuthorization) -> Void)?
    var onAdvertisement: (@MainActor (BLEAdvertisement) -> Void)?

    var authorization: BluetoothAuthorization {
        Self.mapAuthorization(CBManager.authorization)
    }

    var radioState: BluetoothRadioState {
        if let central {
            return Self.mapState(central.state)
        }
        switch authorization {
        case .denied, .restricted:
            return .unauthorized
        case .notDetermined, .allowed:
            return .unknown
        }
    }

    func startScanning() {
        wantsToScan = true
        if central == nil {
            central = CBCentralManager(
                delegate: self,
                queue: nil,
                options: [CBCentralManagerOptionShowPowerAlertKey: false]
            )
        }
        if central?.state == .poweredOn {
            central?.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        }
    }

    func stopScanning() {
        wantsToScan = false
        central?.stopScan()
    }

    func clearRawLogs() {
        recentRawLogs.removeAll()
    }

    // MARK: - CBCentralManagerDelegate

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        let auth = CBManager.authorization
        dispatchOnMainActor {
            self.applyState(Self.mapState(state), authorization: Self.mapAuthorization(auth))
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let peripheralID = peripheral.identifier
        let fallbackName = peripheral.name
        let rssiInt = RSSI.intValue
        let receivedAt = Date()

        let rawManufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []

        var serviceData: [String: Data] = [:]
        if let rawServiceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (uuid, data) in rawServiceData {
                serviceData[uuid.uuidString] = data
            }
        }

        let advLocalName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        let isConnectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue

        dispatchOnMainActor {
            self.processDiscovery(
                peripheralID: peripheralID,
                receivedAt: receivedAt,
                rssi: rssiInt,
                rawManufacturer: rawManufacturer,
                serviceUUIDs: serviceUUIDs,
                serviceData: serviceData,
                localName: advLocalName ?? fallbackName,
                txPowerLevel: txPower,
                isConnectable: isConnectable
            )
        }
    }

    private func applyState(_ mappedState: BluetoothRadioState, authorization mappedAuth: BluetoothAuthorization) {
        if wantsToScan, mappedState == .poweredOn {
            central?.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        } else if mappedState != .poweredOn, mappedState != .unknown {
            // `.unknown` ist nur ein Übergang (Start, Neuverbindung zum Bluetooth-Dienst): Der
            // Scanwunsch bleibt bestehen, damit die Suche bei `.poweredOn` wieder anläuft.
            wantsToScan = false
        }
        onStateChange?(mappedState, mappedAuth)
    }

    private func processDiscovery(
        peripheralID: UUID,
        receivedAt: Date,
        rssi: Int,
        rawManufacturer: Data?,
        serviceUUIDs: [String],
        serviceData: [String: Data],
        localName: String?,
        txPowerLevel: Int?,
        isConnectable: Bool?
    ) {
        let parsedManufacturer = rawManufacturer.flatMap(BLEAdvertisement.parseManufacturerData)
        let ad = BLEAdvertisement(
            peripheralID: peripheralID,
            receivedAt: receivedAt,
            rssi: rssi,
            companyID: parsedManufacturer?.companyID,
            manufacturerPayload: parsedManufacturer?.payload,
            serviceUUIDs: serviceUUIDs,
            serviceData: serviceData,
            localName: localName,
            txPowerLevel: txPowerLevel,
            isConnectable: isConnectable
        )

        #if DEBUG
        appendDebugLog(ad)
        #endif

        onAdvertisement?(ad)
    }

    #if DEBUG
    private func appendDebugLog(_ ad: BLEAdvertisement) {
        let cidHex = ad.companyID.map(BLEHex.formatCompanyID)
        let payloadHex = ad.manufacturerPayload.map { data in
            data.isEmpty ? "—" : BLEHex.formatData(data)
        }
        let summaryParts = [
            cidHex.map { "CID \($0)" },
            ad.serviceUUIDs.isEmpty ? nil : "UUID \(ad.serviceUUIDs.joined(separator: ","))",
            ad.rssi.map { "\($0) dBm" },
        ].compactMap { $0 }

        recentRawLogs.insert(
            RawBLEAdvertisementLog(
                receivedAt: ad.receivedAt,
                companyIDHex: cidHex,
                payloadHex: payloadHex,
                serviceUUIDs: ad.serviceUUIDs,
                rssi: ad.rssi,
                outcomeSummary: summaryParts.isEmpty ? "ohne Kennung" : summaryParts.joined(separator: " · ")
            ),
            at: 0
        )
        if recentRawLogs.count > Self.maxDebugLogs {
            recentRawLogs.removeLast(recentRawLogs.count - Self.maxDebugLogs)
        }
    }
    #endif

    private nonisolated func dispatchOnMainActor(_ work: @MainActor @escaping () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in
                work()
            }
        }
    }

    private nonisolated static func mapAuthorization(_ auth: CBManagerAuthorization) -> BluetoothAuthorization {
        switch auth {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        case .allowedAlways: .allowed
        @unknown default: .notDetermined
        }
    }

    private nonisolated static func mapState(_ state: CBManagerState) -> BluetoothRadioState {
        switch state {
        case .unknown: .unknown
        case .resetting: .resetting
        case .unsupported: .unsupported
        case .unauthorized: .unauthorized
        case .poweredOff: .poweredOff
        case .poweredOn: .poweredOn
        @unknown default: .unknown
        }
    }
}
