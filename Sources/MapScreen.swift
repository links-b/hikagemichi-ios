import SwiftUI
import MapKit

final class SpotAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    let index: Int
    init(spot: Spot, index: Int) {
        self.coordinate = spot.coordinate
        self.title = spot.name
        self.subtitle = spot.note
        self.index = index
    }
}

/// 全画面の地図。よくある地図アプリの見た目に寄せ、装飾は足さない。
struct MapScreen: UIViewRepresentable {
    let course: Course?
    let shadows: [MKPolygon]
    let spots: [Spot]
    @Binding var selectedIndex: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = false
        map.showsScale = false
        map.pointOfInterestFilter = .init(including: [.park, .publicTransport])
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.showsTraffic = false
        map.preferredConfiguration = config
        map.isAccessibilityElement = true
        map.accessibilityLabel = "地図。現在地のまわりの日陰と散歩コースを表示します。"
        map.setRegion(MKCoordinateRegion(
            center: .init(latitude: 35.6626, longitude: 139.7414),
            latitudinalMeters: 1400, longitudinalMeters: 1400), animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator

        // 影（毎回まるごと入れ替える。188 棟程度なら時刻スライダーでも間に合う）
        if c.shadowSignature != shadows.signature {
            map.removeOverlays(map.overlays.filter { $0 is ShadowPolygon })
            let wrapped = shadows.map { ShadowPolygon(polygon: $0) }
            map.addOverlays(wrapped, level: .aboveRoads)
            c.shadowSignature = shadows.signature
        }

        // ルート
        if c.routeCourseID != course?.id {
            map.removeOverlays(map.overlays.filter { $0 is RoutePolyline })
            map.removeAnnotations(map.annotations.filter { $0 is SpotAnnotation })
            if let course {
                var coords = course.coordinates
                if coords.count >= 2 {
                    let line = RoutePolyline(coordinates: &coords, count: coords.count)
                    map.addOverlay(line, level: .aboveRoads)
                }
                let anns = course.spots.enumerated().map { SpotAnnotation(spot: $1, index: $0) }
                map.addAnnotations(anns)
                if coords.count >= 2 {
                    let rect = MKPolyline(coordinates: &coords, count: coords.count).boundingMapRect
                    map.setVisibleMapRect(rect, edgePadding: .init(top: 120, left: 48, bottom: 300, right: 48),
                                          animated: true)
                }
            }
            c.routeCourseID = course?.id
            c.selected = -1
        }

        // 選択中のスポット
        if c.selected != selectedIndex, course != nil {
            c.selected = selectedIndex
            for case let a as SpotAnnotation in map.annotations {
                map.view(for: a)?.applySelection(a.index == selectedIndex)
                if a.index == selectedIndex {
                    map.setCenter(a.coordinate, animated: true)
                }
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let parent: MapScreen
        var shadowSignature: String = "init"
        var routeCourseID: String? = "init"
        var selected: Int = -1
        init(_ parent: MapScreen) { self.parent = parent }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? ShadowPolygon {
                let r = MKPolygonRenderer(polygon: poly)
                r.fillColor = Theme.shadowFillUI
                r.strokeColor = .clear
                r.lineWidth = 0
                return r
            }
            if let line = overlay as? RoutePolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = Theme.routeBlueUI
                r.lineWidth = 7
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let spot = annotation as? SpotAnnotation else { return nil }
            let id = "spot"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? SpotPinView)
                ?? SpotPinView(annotation: spot, reuseIdentifier: id)
            view.annotation = spot
            view.configure(number: spot.index + 1, title: spot.title ?? "")
            view.applySelection(spot.index == self.selected)
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let spot = view.annotation as? SpotAnnotation else { return }
            mapView.deselectAnnotation(spot, animated: false)
            parent.selectedIndex = spot.index
        }
    }
}

/// 種類で描き分けるための印
final class ShadowPolygon: MKPolygon {
    convenience init(polygon: MKPolygon) {
        let n = polygon.pointCount
        let buf = UnsafeMutablePointer<CLLocationCoordinate2D>.allocate(capacity: n)
        defer { buf.deallocate() }
        polygon.getCoordinates(buf, range: NSRange(location: 0, length: n))
        self.init(coordinates: buf, count: n)
    }
}
final class RoutePolyline: MKPolyline {}

extension Array where Element == MKPolygon {
    /// 影を入れ替えるべきかの判定に使う軽い指紋
    var signature: String {
        guard let first, first.pointCount > 0 else { return "0" }
        let c = first.coordinate
        return "\(count)-\(Int(c.latitude * 1e5))-\(Int(c.longitude * 1e5))"
    }
}

/// 白い丸に番号。選択中だけ青。
final class SpotPinView: MKAnnotationView {
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        centerOffset = .zero
        backgroundColor = .white
        layer.cornerRadius = 15
        layer.borderWidth = 2
        layer.borderColor = UIColor(white: 0.15, alpha: 1).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.frame = bounds
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.textColor = UIColor(white: 0.12, alpha: 1)
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(number: Int, title: String) {
        label.text = "\(number)"
        accessibilityLabel = "スポット\(number)、\(title)"
    }

    func applySelection(_ selected: Bool) {
        backgroundColor = selected ? Theme.routeBlueUI : .white
        label.textColor = selected ? .white : UIColor(white: 0.12, alpha: 1)
        layer.borderColor = (selected ? Theme.routeBlueUI : UIColor(white: 0.15, alpha: 1)).cgColor
        transform = selected ? CGAffineTransform(scaleX: 1.22, y: 1.22) : .identity
        accessibilityTraits = selected ? [.button, .selected] : [.button]
    }
}
