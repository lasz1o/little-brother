import Foundation
import LBDomain
import Testing

/// Alle Swift-Pack-Enums müssen exakt contracts/enums.json entsprechen (Namen und Zahlen).
@Suite("Enum-Treue zu contracts/enums.json")
struct EnumContractTests {
    private static let contract: [String: [String: Int]] = {
        let object = try! JSONSerialization.jsonObject(with: Contracts.data("enums.json")) as! [String: Any]
        return object.compactMapValues { $0 as? [String: Int] }
    }()

    /// `street_lamp` ↔ `streetLamp`, `openstreetmap` ↔ `openStreetMap`.
    private static func normalized(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: "").lowercased()
    }

    private static func swiftValues<E: PackEnum>(_ type: E.Type) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: E.allCases.map { (normalized(String(describing: $0)), $0.rawValue) })
    }

    private static func contractValues(_ key: String) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: (contract[key] ?? [:]).map { (normalized($0.key), $0.value) })
    }

    @Test("Vertrag enthält genau die erwarteten Enum-Gruppen")
    func contractGroups() {
        #expect(Set(Self.contract.keys) == ["camera_status", "camera_type", "mount_type", "zone", "area", "alpr", "source_kind", "hint_policy"])
    }

    @Test("Namen und Rohwerte stimmen überein")
    func rawValuesMatch() {
        #expect(Self.swiftValues(CameraStatus.self) == Self.contractValues("camera_status"))
        #expect(Self.swiftValues(CameraType.self) == Self.contractValues("camera_type"))
        #expect(Self.swiftValues(MountType.self) == Self.contractValues("mount_type"))
        #expect(Self.swiftValues(SurveillanceZone.self) == Self.contractValues("zone"))
        #expect(Self.swiftValues(SurveillanceArea.self) == Self.contractValues("area"))
        #expect(Self.swiftValues(ALPRCapability.self) == Self.contractValues("alpr"))
        #expect(Self.swiftValues(SourceKind.self) == Self.contractValues("source_kind"))
        #expect(Self.swiftValues(HintPolicy.self) == Self.contractValues("hint_policy"))
    }

    @Test("Unbekannte Zahlen werden zum Fallback, nie zum Absturz")
    func unknownValuesFallBack() {
        #expect(CameraStatus(packValue: 42) == .unknown)
        #expect(CameraType(packValue: -1) == .unknown)
        #expect(MountType(packValue: 5) == .other)
        #expect(SurveillanceZone(packValue: 7) == .other)
        #expect(SurveillanceArea(packValue: 4) == .unknown)
        #expect(ALPRCapability(packValue: 3) == .unknown)
        #expect(SourceKind(packValue: 3) == .unknown)
        // Fail-safe: unbekannte Hinweissperre bleibt eine Sperre (pack-format-v1.md §4.1).
        #expect(HintPolicy(packValue: 2) == .suppressedOther)
        #expect(HintPolicy.fallback != .allowed)
    }
}
