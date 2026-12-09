import Foundation
import LBDomain

/// Rohdaten-Eintrag eines empfangenen BLE-Pakets ausschließlich für die Entwickleransicht in
/// Debug-Builds; im Release-Build werden keine Paketlisten gesammelt.
public struct RawBLEAdvertisementLog: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let receivedAt: Date
    public let companyIDHex: String?
    public let payloadHex: String?
    public let serviceUUIDs: [String]
    public let rssi: Int?
    public let outcomeSummary: String

    public init(
        id: UUID = UUID(),
        receivedAt: Date,
        companyIDHex: String?,
        payloadHex: String?,
        serviceUUIDs: [String],
        rssi: Int?,
        outcomeSummary: String
    ) {
        self.id = id
        self.receivedAt = receivedAt
        self.companyIDHex = companyIDHex
        self.payloadHex = payloadHex
        self.serviceUUIDs = serviceUUIDs
        self.rssi = rssi
        self.outcomeSummary = outcomeSummary
    }
}

/// Plattformunabhängiges Protokoll eines Vordergrund-BLE-Scanners.
@MainActor
public protocol GlassesScanning: AnyObject {
    var authorization: BluetoothAuthorization { get }
    var radioState: BluetoothRadioState { get }
    var onStateChange: (@MainActor (BluetoothRadioState, BluetoothAuthorization) -> Void)? { get set }
    var onAdvertisement: (@MainActor (BLEAdvertisement) -> Void)? { get set }
    func startScanning()
    func stopScanning()
    var recentRawLogs: [RawBLEAdvertisementLog] { get }
    func clearRawLogs()
}
