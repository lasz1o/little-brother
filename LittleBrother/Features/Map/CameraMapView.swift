import LBAppCore
import LBDomain
import MapKit
import SwiftUI

/// `MKMapView` mit Clustering (die SwiftUI-`Map` kann bis zum iOS-27-SDK nicht clustern).
/// Wendet nur Diffs an und meldet den sichtbaren Ausschnitt an das `MapModel`.
struct CameraMapView: UIViewRepresentable {
    let model: MapModel
    let content: MapModel.Content?
    let focus: MapModel.Focus?
    let selectionID: CameraID?
    let showsUserLocation: Bool
    let reduceMotion: Bool
    /// Höhe der eigenen Leiste am unteren Rand; hebt Apples Kartenhinweise darüber.
    let bottomInset: CGFloat

    func makeCoordinator() -> CameraMapCoordinator {
        CameraMapCoordinator(model: model)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.register(CameraMarkerView.self, forAnnotationViewWithReuseIdentifier: CameraMarkerView.reuseIdentifier)
        mapView.register(CameraClusterView.self, forAnnotationViewWithReuseIdentifier: CameraClusterView.reuseIdentifier)
        mapView.register(AggregateMarkerView.self, forAnnotationViewWithReuseIdentifier: AggregateMarkerView.reuseIdentifier)
        let configuration = MKStandardMapConfiguration()
        configuration.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = configuration
        mapView.selectableMapFeatures = []
        mapView.showsCompass = true
        mapView.isPitchEnabled = false
        mapView.accessibilityIdentifier = "map.view"
        mapView.setRegion(MKCoordinateRegion(model.visibleRect ?? model.initialRect), animated: false)
        context.coordinator.attach(mapView, appliedFocusID: model.focus?.id)
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.reduceMotion = reduceMotion
        if mapView.showsUserLocation != showsUserLocation {
            mapView.showsUserLocation = showsUserLocation
        }
        coordinator.applyBottomInset(bottomInset, to: mapView)
        coordinator.apply(content)
        coordinator.apply(focus)
        coordinator.sync(selectionID: selectionID)
    }

    static func dismantleUIView(_ mapView: MKMapView, coordinator: CameraMapCoordinator) {
        mapView.delegate = nil
    }
}

@MainActor
final class CameraMapCoordinator: NSObject, MKMapViewDelegate {
    private let model: MapModel
    private weak var mapView: MKMapView?
    var reduceMotion = false

    private var cameraAnnotations: [CameraID: CameraAnnotation] = [:]
    private var aggregateAnnotations: [String: AggregateAnnotation] = [:]
    private var appliedContent: MapModel.Content?
    private var appliedFocusID: Int?
    private var appliedBottomInset: CGFloat?

    init(model: MapModel) {
        self.model = model
    }

    func attach(_ mapView: MKMapView, appliedFocusID: Int?) {
        self.mapView = mapView
        self.appliedFocusID = appliedFocusID
    }

    /// Unterer Rand für Apples Kartenhinweise. Nur bei Änderung und immer als vollständiger Wert
    /// setzen: Der Getter von `layoutMargins` enthält den sicheren Bereich. Ein Lesen-Ändern-Schreiben
    /// (`layoutMargins.bottom = …`) schreibt ihn als festen Rand zurück, sodass er sich bei jedem
    /// Update aufaddiert (iPhone Duo mit seitlicher Tab-Leiste, Querformat). Wird der Rand breiter als
    /// die Karte, rechnet MapKit Regionen ohne Breite und springt in den Nordpazifik.
    func applyBottomInset(_ inset: CGFloat, to mapView: MKMapView) {
        guard inset != appliedBottomInset else { return }
        appliedBottomInset = inset
        mapView.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: inset, right: 0)
    }

    // MARK: Inhalt

    func apply(_ content: MapModel.Content?) {
        guard let mapView else { return }
        mapView.accessibilityValue = Self.summary(of: content)
        guard content != appliedContent else { return }
        appliedContent = content
        switch content {
        case .cameras(let cameras):
            removeAggregates(from: mapView)
            applyCameras(cameras, to: mapView)
        case .aggregates(let aggregates, let cellSize):
            removeCameras(from: mapView)
            applyAggregates(aggregates, cellSize: cellSize, to: mapView)
        case nil:
            removeCameras(from: mapView)
            removeAggregates(from: mapView)
        }
    }

    /// Kurzfassung des Karteninhalts für VoiceOver, z. B. „35 Kameras auf der Karte“.
    static func summary(of content: MapModel.Content?) -> String? {
        switch content {
        case nil:
            return nil
        case .cameras(let cameras):
            switch cameras.count {
            case 0: return String(localized: "Keine bekannten Kameras auf der Karte")
            case 1: return String(localized: "1 Kamera auf der Karte")
            default: return String(localized: "\(cameras.count.formatted()) Kameras auf der Karte")
            }
        case .aggregates(let aggregates, _):
            let total = aggregates.reduce(0) { $0 + $1.count }.formatted()
            return aggregates.count == 1
                ? String(localized: "\(total) Kameras auf der Karte, in einem Bereich zusammengefasst")
                : String(localized: "\(total) Kameras auf der Karte, in \(aggregates.count) Bereichen zusammengefasst")
        }
    }

    private func applyCameras(_ cameras: [Camera], to mapView: MKMapView) {
        var incoming: [CameraID: Camera] = [:]
        for camera in cameras { incoming[camera.id] = camera }
        var removed: [CameraAnnotation] = []
        for (id, annotation) in cameraAnnotations where incoming[id] != annotation.camera {
            removed.append(annotation)
            cameraAnnotations[id] = nil
        }
        var added: [CameraAnnotation] = []
        for camera in incoming.values where cameraAnnotations[camera.id] == nil {
            let annotation = CameraAnnotation(camera: camera)
            cameraAnnotations[camera.id] = annotation
            added.append(annotation)
        }
        if !removed.isEmpty { mapView.removeAnnotations(removed) }
        if !added.isEmpty { mapView.addAnnotations(added) }
    }

    private func applyAggregates(_ aggregates: [CameraAggregate], cellSize: Double, to mapView: MKMapView) {
        var incoming: [String: CameraAggregate] = [:]
        for aggregate in aggregates { incoming["\(cellSize)/\(aggregate.id)"] = aggregate }
        var removed: [AggregateAnnotation] = []
        for (key, annotation) in aggregateAnnotations where incoming[key] != annotation.aggregate {
            removed.append(annotation)
            aggregateAnnotations[key] = nil
        }
        var added: [AggregateAnnotation] = []
        for (key, aggregate) in incoming where aggregateAnnotations[key] == nil {
            let annotation = AggregateAnnotation(aggregate: aggregate)
            aggregateAnnotations[key] = annotation
            added.append(annotation)
        }
        if !removed.isEmpty { mapView.removeAnnotations(removed) }
        if !added.isEmpty { mapView.addAnnotations(added) }
    }

    private func removeCameras(from mapView: MKMapView) {
        guard !cameraAnnotations.isEmpty else { return }
        mapView.removeAnnotations(Array(cameraAnnotations.values))
        cameraAnnotations.removeAll()
    }

    private func removeAggregates(from mapView: MKMapView) {
        guard !aggregateAnnotations.isEmpty else { return }
        mapView.removeAnnotations(Array(aggregateAnnotations.values))
        aggregateAnnotations.removeAll()
    }

    // MARK: Fokus und Auswahl

    func apply(_ focus: MapModel.Focus?) {
        guard let mapView, let focus, focus.id != appliedFocusID else { return }
        appliedFocusID = focus.id
        mapView.setRegion(mapView.regionThatFits(MKCoordinateRegion(focus.rect)), animated: !reduceMotion)
    }

    func sync(selectionID: CameraID?) {
        guard let mapView, selectionID == nil else { return }
        for annotation in mapView.selectedAnnotations {
            mapView.deselectAnnotation(annotation, animated: false)
        }
    }

    private func zoom(to rect: MKMapRect, in mapView: MKMapView) {
        // Ungültige oder leere Rechtecke (z. B. Cluster ohne Mitglieder während eines Diffs)
        // würden sonst NaN erzeugen und MapKit in den Nordpazifik verschieben.
        guard !rect.isNull,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite
        else { return }
        let centerCoordinate = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        guard CLLocationCoordinate2DIsValid(centerCoordinate), abs(centerCoordinate.latitude) < 85 else { return }
        // Mindestens ca. 200 m, damit Punkte am selben Ort nicht unendlich vergrößert werden.
        let minimum = MKMapPointsPerMeterAtLatitude(centerCoordinate.latitude) * 200
        let size = max(minimum, max(rect.width, rect.height))
        guard size.isFinite, size > 0 else { return }
        let padded = MKMapRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
        mapView.setVisibleMapRect(
            padded,
            edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 60, right: 40),
            animated: !reduceMotion
        )
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        guard mapView.bounds.width > 0 else { return }
        model.visibleRegionChanged(GeoRect.visible(in: mapView), widthPoints: mapView.bounds.width)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        switch annotation {
        case is CameraAnnotation:
            mapView.dequeueReusableAnnotationView(withIdentifier: CameraMarkerView.reuseIdentifier, for: annotation)
        case is MKClusterAnnotation:
            mapView.dequeueReusableAnnotationView(withIdentifier: CameraClusterView.reuseIdentifier, for: annotation)
        case is AggregateAnnotation:
            mapView.dequeueReusableAnnotationView(withIdentifier: AggregateMarkerView.reuseIdentifier, for: annotation)
        default:
            nil
        }
    }

    /// Eigener Clustertitel, damit auch MapKits Bedienungshilfen die Anzahl nennen.
    func mapView(_ mapView: MKMapView, clusterAnnotationForMemberAnnotations memberAnnotations: [any MKAnnotation])
        -> MKClusterAnnotation
    {
        let cluster = MKClusterAnnotation(memberAnnotations: memberAnnotations)
        cluster.title = String(localized: "Gruppe mit \(memberAnnotations.count) Kameras")
        cluster.subtitle = nil
        return cluster
    }

    func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
        switch annotation {
        case let camera as CameraAnnotation:
            model.select(camera.camera)
        case let cluster as MKClusterAnnotation:
            mapView.deselectAnnotation(cluster, animated: false)
            let members = cluster.memberAnnotations.filter { CLLocationCoordinate2DIsValid($0.coordinate) }
            guard !members.isEmpty else { return }
            let rect = members.reduce(MKMapRect.null) { partial, member in
                partial.union(MKMapRect(origin: MKMapPoint(member.coordinate), size: MKMapSize(width: 0, height: 0)))
            }
            zoom(to: rect, in: mapView)
        case let aggregate as AggregateAnnotation:
            mapView.deselectAnnotation(aggregate, animated: false)
            zoom(to: MKMapRect(aggregate.aggregate.bounds), in: mapView)
        default:
            break
        }
    }

    func mapView(_ mapView: MKMapView, didDeselect annotation: any MKAnnotation) {
        // Nur echte Abwahl durch den Nutzer beendet die Auswahl; beim Entfernen per Diff
        // (Ausschnitt- oder Packwechsel) bleibt sie bestehen und wird vom Modell neu aufgelöst.
        guard let deselected = annotation as? CameraAnnotation,
              cameraAnnotations[deselected.camera.id] === deselected
        else { return }
        // Beim Wechsel auf eine andere Kamera folgt die neue Auswahl im selben Durchlauf.
        Task { [weak self, weak mapView] in
            guard let mapView, mapView.selectedAnnotations.isEmpty else { return }
            self?.model.clearSelection()
        }
    }
}
