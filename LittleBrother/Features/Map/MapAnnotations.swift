import LBDomain
import MapKit
import UIKit

/// Einzelkamera auf der Karte. Unveränderlich; geänderte Kameradaten ersetzen die Annotation.
nonisolated final class CameraAnnotation: NSObject, MKAnnotation {
    let camera: Camera
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?

    init(camera: Camera) {
        self.camera = camera
        coordinate = CLLocationCoordinate2D(latitude: camera.coordinate.latitude, longitude: camera.coordinate.longitude)
        title = CameraPresentation.title(for: camera)
        subtitle = camera.source.kind.displayName
    }
}

/// Aggregierte Rasterzelle bei weitem Zoom.
nonisolated final class AggregateAnnotation: NSObject, MKAnnotation {
    let aggregate: CameraAggregate
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(aggregate: CameraAggregate) {
        self.aggregate = aggregate
        coordinate = CLLocationCoordinate2D(latitude: aggregate.coordinate.latitude, longitude: aggregate.coordinate.longitude)
        title = aggregate.count == 1 ? String(localized: "1 Kamera") : String(localized: "\(aggregate.count) Kameras")
    }
}

/// Kamera-Marker: Glyph je Bauform, Kennzeichenerfassung mit eigenem Glyph und eigener Farbe.
final class CameraMarkerView: MKMarkerAnnotationView {
    static let reuseIdentifier = "lb.camera"
    static let clusterIdentifier = "lb.camera"

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        clusteringIdentifier = Self.clusterIdentifier
        titleVisibility = .hidden
        subtitleVisibility = .hidden
        collisionMode = .circle
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    override func prepareForDisplay() {
        super.prepareForDisplay()
        guard let camera = (annotation as? CameraAnnotation)?.camera else { return }
        clusteringIdentifier = Self.clusterIdentifier
        markerTintColor = camera.alpr == .yes ? LBColor.alprMarker : LBColor.cameraMarker
        glyphTintColor = LBColor.onAccentUI
        glyphImage = UIImage(systemName: CameraPresentation.markerSymbol(for: camera))
        accessibilityLabel = CameraPresentation.accessibilityLabel(for: camera, distanceMeters: nil)
        accessibilityHint = String(localized: "Zeigt die Kurzinfo.")
    }
}

/// MapKit-Cluster aus Einzelkameras mit Anzahl.
final class CameraClusterView: MKMarkerAnnotationView {
    static let reuseIdentifier = "lb.cluster"

    override func prepareForDisplay() {
        super.prepareForDisplay()
        guard let cluster = annotation as? MKClusterAnnotation else { return }
        let count = cluster.memberAnnotations.count
        let containsALPR = cluster.memberAnnotations.contains { ($0 as? CameraAnnotation)?.camera.alpr == .yes }
        markerTintColor = LBColor.clusterMarker
        glyphText = count < 1_000 ? "\(count)" : "999+"
        titleVisibility = .hidden
        subtitleVisibility = .hidden
        displayPriority = .defaultHigh
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = containsALPR
            ? String(localized: "Gruppe mit \(count) Kameras, auch mit Kennzeichenerfassung")
            : String(localized: "Gruppe mit \(count) Kameras")
        accessibilityHint = String(localized: "Vergrößert die Karte auf diese Gruppe.")
    }
}

/// Rasterzelle als Kreis mit Anzahl; Größe wächst logarithmisch mit der Anzahl.
final class AggregateMarkerView: MKAnnotationView {
    static let reuseIdentifier = "lb.aggregate"
    private let countLabel = UILabel()

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        collisionMode = .circle
        backgroundColor = LBColor.aggregateFill
        layer.borderWidth = 2
        countLabel.font = .systemFont(ofSize: 13, weight: .bold)
        countLabel.textAlignment = .center
        countLabel.textColor = .label
        countLabel.adjustsFontSizeToFitWidth = true
        countLabel.minimumScaleFactor = 0.6
        addSubview(countLabel)
        isAccessibilityElement = true
        accessibilityTraits = .button
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: AggregateMarkerView, _: UITraitCollection) in
            view.updateBorderColor()
        }
    }

    private func updateBorderColor() {
        layer.borderColor = LBColor.aggregateStroke.resolvedColor(with: traitCollection).cgColor
    }

    override func prepareForDisplay() {
        super.prepareForDisplay()
        guard let aggregate = (annotation as? AggregateAnnotation)?.aggregate else { return }
        let count = aggregate.count
        let diameter = min(64, 34 + 6 * log10(Double(max(1, count))))
        // Überlappende Zellen: die mit mehr Kameras bleibt sichtbar, statt dass Zahlen übereinanderliegen.
        displayPriority = MKFeatureDisplayPriority(rawValue: Float(min(990, 500 + 100 * log10(Double(max(1, count))))))
        frame = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        layer.cornerRadius = diameter / 2
        countLabel.frame = bounds.insetBy(dx: 4, dy: 4)
        countLabel.text = count < 10_000 ? count.formatted() : count.formatted(.number.notation(.compactName))
        updateBorderColor()
        accessibilityLabel = count == 1
            ? String(localized: "Bereich mit 1 Kamera")
            : String(localized: "Bereich mit \(count) Kameras")
        accessibilityHint = String(localized: "Vergrößert die Karte auf diesen Bereich.")
    }
}

extension GeoRect {
    /// Ausschnitt über die gesamte Kartenfläche (Begrenzungsrechteck der vier Ecken, auch bei
    /// gedrehter Karte). `visibleMapRect` spart verdeckte Ränder aus und würde Kameras am oberen
    /// und unteren Bildrand weglassen; Längen kommen hier bereits normiert auf [-180, 180].
    static func visible(in mapView: MKMapView) -> GeoRect {
        let world = GeoRect(minLatitude: -85.0511, maxLatitude: 85.0511, minLongitude: -180, maxLongitude: 180)
        let bounds = mapView.bounds
        let corners = [
            CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
            CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY),
        ].map { mapView.convert($0, toCoordinateFrom: mapView) }
        // Globusansicht bei sehr weitem Zoom: Ecken im All oder mehr als eine Erdhälfte sichtbar.
        guard corners.allSatisfy(CLLocationCoordinate2DIsValid), mapView.region.span.longitudeDelta < 180 else {
            return world
        }
        let latitudes = corners.map(\.latitude)
        let longitudes = corners.map(\.longitude)
        let minLatitude = latitudes.min() ?? world.minLatitude
        let maxLatitude = latitudes.max() ?? world.maxLatitude
        let west = longitudes.min() ?? -180
        let east = longitudes.max() ?? 180
        guard east - west > 180 else {
            return GeoRect(minLatitude: minLatitude, maxLatitude: maxLatitude, minLongitude: west, maxLongitude: east)
        }
        // Über den 180. Längengrad: Westrand ist die kleinste östliche, Ostrand die größte westliche Länge.
        return GeoRect(
            minLatitude: minLatitude,
            maxLatitude: maxLatitude,
            minLongitude: longitudes.filter { $0 >= 0 }.min() ?? 0,
            maxLongitude: longitudes.filter { $0 < 0 }.max() ?? 0
        )
    }
}

extension MKCoordinateRegion {
    init(_ rect: GeoRect) {
        let center = rect.center
        self.init(
            center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
            span: MKCoordinateSpan(latitudeDelta: rect.latitudeSpan, longitudeDelta: rect.longitudeSpan)
        )
    }
}

extension MKMapRect {
    init(_ rect: GeoRect) {
        let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: rect.maxLatitude, longitude: rect.minLongitude))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: rect.minLatitude, longitude: rect.maxLongitude))
        self.init(x: topLeft.x, y: topLeft.y, width: abs(bottomRight.x - topLeft.x), height: abs(bottomRight.y - topLeft.y))
    }
}
