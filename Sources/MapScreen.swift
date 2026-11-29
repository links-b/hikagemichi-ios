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
        map.pointOfInterestFilter = .excludingAll   // 白ベース。彩度のある色は3つだけ
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.showsTraffic = false
        config.pointOfInterestFilter = .excludingAll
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

        // ルート（コースが変わったとき、または日向日陰の塗り分けが変わったときに引き直す）
        let routeSig = (course?.id ?? "-") + "/" + (course?.shadeSignature ?? "-")
        if c.routeSignature != routeSig {
            map.removeOverlays(map.overlays.filter { $0 is RoutePolyline || $0 is RouteCasingPolyline })
            map.removeAnnotations(map.annotations.filter { $0 is SpotAnnotation })
            if let course {
                // 白い縁取りを下に敷く（グレーの地図と影の上でも線が読めるように）
                map.addOverlays(course.routeCasing(), level: .aboveRoads)
                map.addOverlays(course.routeOverlays(), level: .aboveRoads)
                let anns = course.spots.enumerated().map { SpotAnnotation(spot: $1, index: $0) }
                map.addAnnotations(anns)
                var coords = course.coordinates
                if coords.count >= 2, c.zoomedCourseID != course.id {
                    let rect = MKPolyline(coordinates: &coords, count: coords.count).boundingMapRect
                    map.setVisibleMapRect(rect, edgePadding: .init(top: 150, left: 48, bottom: 340, right: 48),
                                          animated: true)
                    c.zoomedCourseID = course.id
                }
            }
            // コースを切り替えた直後は、全体が入るように合わせた画角を
            // スポット1番への寄りで潰さない
            c.selected = selectedIndex
            for case let a as SpotAnnotation in map.annotations {
                (map.view(for: a) as? SpotPinView)?.applySelection(a.index == selectedIndex)
            }
            c.routeSignature = routeSig
        }

        // 選択中のスポット
        if c.selected != selectedIndex, course != nil {
            c.selected = selectedIndex
            for case let a as SpotAnnotation in map.annotations {
                (map.view(for: a) as? SpotPinView)?.applySelection(a.index == selectedIndex)
                if a.index == selectedIndex {
                    map.setCenter(a.coordinate, animated: true)
                }
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let parent: MapScreen
        var shadowSignature: String = "init"
        var routeSignature: String? = "init"
        var zoomedCourseID: String? = nil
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
            if let casing = overlay as? RouteCasingPolyline {
                let r = MKPolylineRenderer(polyline: casing)
                r.strokeColor = UIColor.white.withAlphaComponent(0.95)
                r.lineWidth = 13
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            if let line = overlay as? RoutePolyline {
                let r = MKPolylineRenderer(polyline: line)
                switch line.isShade {
                case .some(true):  r.strokeColor = Theme.routeShadeUI
                case .some(false): r.strokeColor = Theme.routeSunUI
                case .none:        r.strokeColor = Theme.routeBlueUI
                }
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
final class RouteCasingPolyline: MKPolyline {}
final class RoutePolyline: MKPolyline {
    /// 日陰の区間か（nil＝塗り分けの情報が無い＝一色で引く）
    var isShade: Bool? = nil
}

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

extension Course {
    /// 日向日陰の塗り分けが変わったかを見るための指紋
    var shadeSignature: String {
        guard let pts = shade_points, !pts.isEmpty else { return "plain" }
        var bits = 0
        for (i, p) in pts.enumerated() where p.shade { bits &+= (i &+ 1) }
        return "\(pts.count)-\(bits)"
    }

    /// ルートの下に敷く白い縁取り
    func routeCasing() -> [RouteCasingPolyline] {
        var coords = (shade_points?.map(\.coordinate) ?? coordinates)
        guard coords.count >= 2 else { return [] }
        return [RouteCasingPolyline(coordinates: &coords, count: coords.count)]
    }

    /// shade_points があれば日陰＝濃い青・日向＝薄い青で区間ごとに引く。
    /// 無ければ一色の青で1本引く（オフライン時）。
    func routeOverlays() -> [RoutePolyline] {
        if let pts = shade_points, pts.count >= 2 {
            var lines: [RoutePolyline] = []
            var runStart = 0
            for i in 1...pts.count {
                let ended = (i == pts.count) || (pts[i].shade != pts[runStart].shade)
                if ended {
                    // 区間の切れ目でも線がつながるよう、次の点まで含める
                    let upper = min(i, pts.count - 1)
                    var coords = (runStart...upper).map { pts[$0].coordinate }
                    if coords.count >= 2 {
                        let line = RoutePolyline(coordinates: &coords, count: coords.count)
                        line.isShade = pts[runStart].shade
                        lines.append(line)
                    }
                    runStart = i
                    if runStart >= pts.count { break }
                }
            }
            return lines
        }
        var coords = coordinates
        guard coords.count >= 2 else { return [] }
        return [RoutePolyline(coordinates: &coords, count: coords.count)]
    }
}
