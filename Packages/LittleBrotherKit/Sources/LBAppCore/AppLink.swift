import Foundation
import LBDomain

/// Unterstützte Deep Links (`littlebrother://camera/<uuid>`).
public enum AppLink: Hashable, Sendable {
    case camera(CameraID)
    /// Schema passt, Inhalt ist unbekannt oder ungültig.
    case invalid

    public static let scheme = "littlebrother"

    /// `nil`, wenn die URL nicht zu dieser App gehört.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        if url.host()?.lowercased() == "camera", parts.count == 1, let id = CameraID(string: parts[0]) {
            self = .camera(id)
        } else {
            self = .invalid
        }
    }

    public static func url(for id: CameraID) -> URL? {
        URL(string: "\(scheme)://camera/\(id)")
    }
}
