import Foundation
import LBDomain
import Testing

/// Tag-Vorschläge in OSM-Notes nutzen dieselben Werte wie der Pack-Vertrag (contracts/enums.json).
@Suite("Meldungs-Tags gegen contracts/enums.json")
struct ReportTagContractTests {
    private static let contract: [String: [String: Int]] = {
        let object = try! JSONSerialization.jsonObject(with: Contracts.data("enums.json")) as! [String: Any]
        return object.compactMapValues { $0 as? [String: Int] }
    }()

    @Test("camera:type-Werte sind Vertragsnamen mit passender Zahl")
    func cameraTypes() throws {
        let values = try #require(Self.contract["camera_type"])
        for type in CameraType.allCases {
            guard let tag = OSMNoteText.cameraTypeTag(type) else {
                #expect(type == .unknown)
                continue
            }
            #expect(values[tag] == type.rawValue, "\(tag)")
        }
    }

    @Test("camera:mount-Werte sind Vertragsnamen mit passender Zahl")
    func mountTypes() throws {
        let values = try #require(Self.contract["mount_type"])
        var offered: [String] = []
        for mount in MountType.allCases {
            guard let tag = OSMNoteText.cameraMountTag(mount) else { continue }
            offered.append(tag)
            #expect(values[tag] == mount.rawValue, "\(tag)")
        }
        #expect(offered == ["wall", "pole", "ceiling"])
    }
}
