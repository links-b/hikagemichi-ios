import SwiftUI
import MapKit

final class SpotAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    /// カードの index（タップした時にどのカードへ送るか）
    let index: Int
    /// このピンが受け持つカードの index（ループの発着は 2 つ持つ）
    let covers: [Int]
    /// 発着が同じ地点のコースで、始点と終点を 1 本にまとめたピンか
    let isStartGoal: Bool

    init(spot: Spot, index: Int, covers: [Int], isStartGoal: Bool) {
        self.coordinate = spot.coordinate
        self.title = isStartGoal ? "スタート/ゴール" : spot.name
        self.subtitle = spot.note
        self.index = index
        self.covers = covers
        self.isStartGoal = isStartGoal
    }
}

/// 全画面の地図。よくある地図アプリの見た目に寄せ、装飾は足さない。
struct MapScreen: UIViewRepresentable {
    let course: Course?
    let field: RegionalSolarOverlay?
    var groundTextures: [RegionalGroundTexture] = []
    var buildingRoofs: [RegionalBuildingRoof] = []
    let catalog: RegionalAPI.OSMCatalog?
    /// 2点間モードのときの「最短」と「日陰」。コースと同時には出さない。
    var comparison: RouteComparison? = nil
    var controlsBottomY: CGFloat = 0
    @Binding var selectedIndex: Int
    var onSpotSelected: () -> Void = {}
    /// 地図を動かし終わった時に、いま映っている範囲を知らせる（影はこの範囲だけ作る）
    var onVisibleRectChange: (MKMapRect) -> Void = { _ in }
    var onBasemapError: (Error) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = false
        map.showsCompass = false
        map.showsScale = false
        map.pointOfInterestFilter = .excludingAll   // 白ベース。彩度のある色は3つだけ
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.showsTraffic = false
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        map.showsBuildings = false
        context.coordinator.installBasemap(on: map)
        map.isAccessibilityElement = true
        map.accessibilityLabel = "地図。現在地のまわりの日陰と散歩コースを表示します。"
        map.setRegion(MKCoordinateRegion(
            center: .init(latitude: 35.6626, longitude: 139.7414),
            latitudinalMeters: 1400, longitudinalMeters: 1400), animated: false)
        DispatchQueue.main.async { [weak map, weak coordinator = context.coordinator] in
            guard let map else { return }
            coordinator?.reportViewport(of: map)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self

        c.installBasemap(on: map)
        if c.solarOverlay !== field {
            if let old = c.solarOverlay { map.removeOverlay(old) }
            if let field { map.insertOverlay(field, at: 1, level: .aboveLabels) }
            c.solarOverlay = field
        }

        let newGroundTextures = Set(groundTextures.map(\.key))
        for tile in groundTextures where c.groundTextures[tile.key] == nil {
            map.insertOverlay(tile, at: 1, level: .aboveLabels)
            c.groundTextures[tile.key] = tile
        }
        for (key, old) in c.groundTextures where !newGroundTextures.contains(key) {
            map.removeOverlay(old)
            c.groundTextures.removeValue(forKey: key)
        }
        let wantedRoofs = Set(buildingRoofs.map(\.key))
        for roof in buildingRoofs where c.buildingRoofs[roof.key] == nil {
            map.insertOverlay(roof, at: 1 + c.groundTextures.count, level: .aboveLabels)
            c.buildingRoofs[roof.key] = roof
        }
        for (key, old) in c.buildingRoofs where !wantedRoofs.contains(key) {
            map.removeOverlay(old)
            c.buildingRoofs.removeValue(forKey: key)
        }

        let pairSig = comparison?.id
        if c.pairSignature != pairSig {
            c.pairSignature = pairSig
            // 2点間とコースは同じ RoutePolyline を使うので、消すときに相手のぶんまで
            // 消さないよう `isPair` で分けている（ここを一緒にして日陰ルートが消えた）。
            map.removeOverlays(map.overlays.filter {
                $0 is ShortestPolyline || $0 is ShortestCasingPolyline || $0 is RouteSampleCircle
                    || ($0 as? RoutePolyline)?.isPair == true
                    || ($0 as? RouteCasingPolyline)?.isPair == true
            })
            map.removeAnnotations(map.annotations.filter { $0 is EndpointAnnotation })
            c.pairBounds = nil
            if let route = comparison {
                var all: [MKMapPoint] = []
                // 異なる最短ルートは細いグレーで先に描く。
                if let sp = route.shortest, !route.hasIdenticalPaths {
                    var coords = sp.coordinates
                    if coords.count >= 2 {
                        let line = ShortestPolyline(coordinates: &coords, count: coords.count)
                        let casing = ShortestCasingPolyline(coordinates: &coords, count: coords.count)
                        map.addOverlays([casing, line], level: .aboveLabels)
                        all.append(contentsOf: coords.map(MKMapPoint.init))
                    }
                }
                // Keep the complete LineString. Mark only observed raster samples.
                if let shade = route.shade {
                    var coords = shade.coordinates
                    if coords.count >= 2 {
                        let casing = RouteCasingPolyline(coordinates: &coords, count: coords.count)
                        casing.isPair = true
                        let line = RoutePolyline(coordinates: &coords, count: coords.count)
                        line.isPair = true
                        map.addOverlays([casing, line], level: .aboveLabels)
                        all.append(contentsOf: coords.map(MKMapPoint.init))

                        let observations = (shade.shadePoints ?? []).compactMap { observation -> RouteSampleCircle? in
                            guard let shaded = observation.shade else { return nil }
                            let point = RouteSampleCircle(center: observation.coordinate, radius: 5)
                            point.isShade = shaded
                            return point
                        }
                        map.addOverlays(observations, level: .aboveLabels)
                    }
                }
                if let f = route.from {
                    map.addAnnotation(EndpointAnnotation(coordinate: f, label: "発", title: "出発地"))
                    all.append(MKMapPoint(f))
                }
                if let t = route.to {
                    map.addAnnotation(EndpointAnnotation(coordinate: t, label: "着", title: "目的地"))
                    all.append(MKMapPoint(t))
                }
                if all.count >= 2 {
                    // 幅0の MKMapRect を union しても広がらない（片方が empty 扱いで消える）。
                    // 最小最大を自分で取る。
                    var minX = all[0].x, maxX = all[0].x, minY = all[0].y, maxY = all[0].y
                    for p in all {
                        minX = min(minX, p.x); maxX = max(maxX, p.x)
                        minY = min(minY, p.y); maxY = max(maxY, p.y)
                    }
                    c.pairBounds = MKMapRect(x: minX, y: minY,
                                             width: max(maxX - minX, 1), height: max(maxY - minY, 1))
                }
            }
        }

        // ルート（コースが変わったとき、または日向日陰の塗り分けが変わったときに引き直す）
        let routeSig = course?.id
        if c.routeSignature != routeSig {
            map.removeOverlays(map.overlays.filter {
                ($0 as? RoutePolyline)?.isPair == false || ($0 as? RouteCasingPolyline)?.isPair == false
            })
            map.removeAnnotations(map.annotations.filter { $0 is SpotAnnotation })
            c.courseBounds = nil
            if let course {
                // 白い縁取りを下に敷く（グレーの地図と影の上でも線が読めるように）
                map.addOverlays(course.routeCasing(), level: .aboveLabels)
                map.addOverlays(course.routeOverlays(), level: .aboveLabels)
                map.addAnnotations(course.spotAnnotations())
                var coords = course.coordinates
                if coords.count >= 2 {
                    c.courseBounds = MKPolyline(coordinates: &coords, count: coords.count).boundingMapRect
                }
            }
            // コースを切り替えた直後は、全体が入るように合わせた画角を
            // スポット1番への寄りで潰さない
            c.selected = selectedIndex
            c.applySelection(on: map)
            c.routeSignature = routeSig
        }
        c.frameRoute(on: map)

        // 選択中のスポット
        if c.selected != selectedIndex, course != nil {
            c.selected = selectedIndex
            c.applySelection(on: map)
            for case let a as SpotAnnotation in map.annotations where a.covers.contains(selectedIndex) {
                map.setCenter(a.coordinate, animated: true)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MapScreen
        private var tileCatalogKey: [String]?
        private var basemap: RegionalBasemap?
        private var lastViewport: MKMapRect?
        var routeSignature: UUID?
        var courseBounds: MKMapRect?
        var selected: Int = -1
        var solarOverlay: RegionalSolarOverlay?
        var groundTextures: [RegionalGroundTexture.Key: RegionalGroundTexture] = [:]
        var buildingRoofs: [RegionalBuildingRoof.Key: RegionalBuildingRoof] = [:]
        var pairSignature: UUID?
        var pairBounds: MKMapRect?
        private var routeFraming: (id: UUID, top: CGFloat)?
        init(_ parent: MapScreen) { self.parent = parent }

        func frameRoute(on map: MKMapView) {
            guard let id = pairSignature ?? routeSignature, let bounds = pairBounds ?? courseBounds else {
                routeFraming = nil
                return
            }
            guard map.bounds.height > 50 else { return }
            let bottomOfControls = parent.controlsBottomY - map.convert(CGPoint.zero, to: nil).y
            let minimumTop: CGFloat = pairSignature == nil ? 160 : 235
            let top = min(map.bounds.height * 0.65, max(minimumTop, bottomOfControls + 24))
            if let routeFraming, routeFraming.id == id, abs(routeFraming.top - top) < 4 { return }
            routeFraming = (id, top)
            DispatchQueue.main.async { [weak self, weak map] in
                guard self?.routeFraming?.id == id, self?.routeFraming?.top == top, let map else { return }
                map.setVisibleMapRect(bounds, edgePadding: .init(top: top, left: 48, bottom: 105, right: 80),
                                      animated: true)
            }
        }

        func installBasemap(on map: MKMapView) {
            let key = RegionalBasemap.catalogKey(parent.catalog)
            // カタログがまだ来ていない間は何も敷かない（敷くと真っ白になる）
            guard !key.isEmpty else { return }
            guard tileCatalogKey != key else { return }
            tileCatalogKey = key
            let previous = basemap
            let overlay = RegionalBasemap(catalog: parent.catalog) { [weak self] error in
                guard let self, self.tileCatalogKey == key else { return }
                self.parent.onBasemapError(error)
            }
            basemap = overlay
            map.insertOverlay(overlay, at: 0, level: .aboveLabels)
            if let previous { map.removeOverlay(previous) }
        }

        func reportViewport(of map: MKMapView) {
            let rect = map.visibleMapRect
            guard map.bounds.width > 50, !rect.isEmpty else { return }
            if let last = lastViewport,
               last.minX == rect.minX, last.minY == rect.minY, last.width == rect.width, last.height == rect.height {
                return
            }
            lastViewport = rect
            parent.onVisibleRectChange(rect)
        }

        func applySelection(on map: MKMapView) {
            for case let a as SpotAnnotation in map.annotations {
                (map.view(for: a) as? SpotPinView)?.applySelection(a.covers.contains(selected))
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            reportViewport(of: mapView)
        }

        func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) {
            if lastViewport == nil { reportViewport(of: mapView) }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tiles = overlay as? RegionalBasemap {
                return MKTileOverlayRenderer(tileOverlay: tiles)
            }
            if let tile = overlay as? RegionalGroundTexture {
                return RegionalGroundTextureRenderer(overlay: tile)
            }
            if let roof = overlay as? RegionalBuildingRoof {
                return RegionalBuildingRoofRenderer(overlay: roof)
            }
            if let solar = overlay as? RegionalSolarOverlay {
                return RegionalSolarRenderer(overlay: solar)
            }
            if let sample = overlay as? RouteSampleCircle {
                let renderer = MKCircleRenderer(circle: sample)
                renderer.fillColor = sample.isShade ? Theme.routeShadeUI : Theme.routeSunUI
                renderer.strokeColor = .white
                renderer.lineWidth = 1
                return renderer
            }
            if let casing = overlay as? ShortestCasingPolyline {
                let r = MKPolylineRenderer(polyline: casing)
                r.strokeColor = .white
                r.lineWidth = 8
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            if let short = overlay as? ShortestPolyline {
                let r = MKPolylineRenderer(polyline: short)
                r.strokeColor = UIColor(white: 0.28, alpha: 1)
                r.lineWidth = 4
                r.lineDashPattern = [10, 6]
                r.lineCap = .round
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
                r.strokeColor = line.isPair ? Theme.routeBlueUI : Theme.courseRouteUI
                r.lineWidth = 7
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let end = annotation as? EndpointAnnotation {
                let id = "endpoint"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? SpotPinView)
                    ?? SpotPinView(annotation: end, reuseIdentifier: id)
                view.annotation = end
                view.configureLabel(end.label, accessibility: end.title ?? end.label)
                view.applySelection(end.label == "着")
                return view
            }
            guard let spot = annotation as? SpotAnnotation else { return nil }
            let id = "spot"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? SpotPinView)
                ?? SpotPinView(annotation: spot, reuseIdentifier: id)
            view.annotation = spot
            view.configure(number: spot.index + 1, title: spot.title ?? "",
                           isStartGoal: spot.isStartGoal)
            view.applySelection(spot.covers.contains(self.selected))
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let spot = view.annotation as? SpotAnnotation else { return }
            mapView.deselectAnnotation(spot, animated: false)
            parent.selectedIndex = spot.index
            parent.onSpotSelected()
        }
    }
}

/// 種類で描き分けるための印
final class ShortestPolyline: MKPolyline {}
final class ShortestCasingPolyline: MKPolyline {}
final class RouteCasingPolyline: MKPolyline {
    /// 2点間モードの線か（コースの線と取り違えて消さないための印）
    var isPair = false
}

/// 2点間モードの出発地・目的地
final class EndpointAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let label: String
    let title: String?
    init(coordinate: CLLocationCoordinate2D, label: String, title: String) {
        self.coordinate = coordinate
        self.label = label
        self.title = title
    }
}
final class RoutePolyline: MKPolyline {
    var isPair = false
}
final class RouteSampleCircle: MKCircle {
    var isShade = false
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
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 「発」「着」のような短い字だけのピン
    func configureLabel(_ text: String, accessibility: String) {
        label.text = text
        label.font = .systemFont(ofSize: 13, weight: .heavy)
        accessibilityLabel = accessibility
    }

    func configure(number: Int, title: String, isStartGoal: Bool) {
        // 発着が同じコースでは、始点と終点のピンが重なって読めなかった（2026-11-29 修正）。
        // 1 本にまとめて「発着」と出す。
        label.text = isStartGoal ? "発着" : "\(number)"
        label.font = .systemFont(ofSize: isStartGoal ? 11 : 15, weight: .bold)
        accessibilityLabel = isStartGoal ? "スタートとゴール、\(title)" : "スポット\(number)、\(title)"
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
    func spotAnnotations() -> [SpotAnnotation] {
        spots.enumerated().map { index, spot in
            SpotAnnotation(spot: spot, index: index, covers: [index], isStartGoal: mode == .loop && index == 0)
        }
    }

    func routeCasing() -> [RouteCasingPolyline] {
        var coords = coordinates
        guard coords.count >= 2 else { return [] }
        return [RouteCasingPolyline(coordinates: &coords, count: coords.count)]
    }

    func routeOverlays() -> [RoutePolyline] {
        var coords = coordinates
        guard coords.count >= 2 else { return [] }
        return [RoutePolyline(coordinates: &coords, count: coords.count)]
    }
}
