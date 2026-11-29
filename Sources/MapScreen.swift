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
    let field: ShadowEngine.Field?
    let spots: [Spot]
    /// 2点間モードのときの「最短」と「日陰」。コースと同時には出さない。
    var route: RouteAPI.Response? = nil
    @Binding var selectedIndex: Int
    /// 地図を動かし終わった時に、いま映っている範囲を知らせる（影はこの範囲だけ作る）
    var onVisibleRectChange: (MKMapRect) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        // スクリーンショット時は現在地の青丸を出さない。
        // `showsUserLocation = true` は MapKit 自身が位置情報の許可ダイアログを出すので、
        // 自動撮影が必ずダイアログに塞がれる（LocationProvider を黙らせるだけでは足りない）。
        map.showsUserLocation = !ProcessInfo.processInfo.arguments.contains("-autocourse")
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
        // 最初の1回だけは delegate が来る前に知らせる（起動直後に影を作るため）。
        // レイアウト前の MKMapView は `visibleMapRect` にあてにならない値を返すので、
        // 幅が付いてからにする（0棟になって影が消えるのを実際に踏んだ）。
        DispatchQueue.main.async { [weak map] in
            guard let map, map.bounds.width > 50 else { return }
            onVisibleRectChange(map.visibleMapRect)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self

        // 影は 1 枚の CGPath を持つ overlay 1 個だけ。
        // 以前は MKPolygon を棟ごとに足していて、PLATEAU 8万棟では指が止まった。
        if c.shadowSignature != (field?.signature ?? "none") {
            let tI = CFAbsoluteTimeGetCurrent()
            if let old = c.shadowOverlay { map.removeOverlay(old) }
            c.shadowOverlay = nil
            if let field, let mask = field.mask?.makeClipMask() {
                let overlay = ShadowOverlay(mask: mask, mapRect: field.mapRect)
                map.addOverlay(overlay, level: .aboveRoads)
                c.shadowOverlay = overlay
            }
            c.shadowSignature = field?.signature ?? "none"
            Perf.log(String(format: "影 overlay 入れ替え（main） %.1fms / %d overlay",
                            (CFAbsoluteTimeGetCurrent() - tI) * 1000,
                            c.shadowOverlay == nil ? 0 : 1))
        }

        // 2点間（最短 vs 日陰）
        let pairSig = route.map { r in
            "\(r.from?.lat ?? 0),\(r.from?.lon ?? 0)>\(r.to?.lat ?? 0),\(r.to?.lon ?? 0)/"
            + "\(r.shortest?.polyline.count ?? 0)/\(r.shady?.shade_points?.count ?? 0)/"
            + (r.comparison?.headline ?? "")
        } ?? "-"
        if c.pairSignature != pairSig {
            c.pairSignature = pairSig
            // 2点間とコースは同じ RoutePolyline を使うので、消すときに相手のぶんまで
            // 消さないよう `isPair` で分けている（ここを一緒にして日陰ルートが消えた）。
            map.removeOverlays(map.overlays.filter {
                $0 is ShortestPolyline
                    || ($0 as? RoutePolyline)?.isPair == true
                    || ($0 as? RouteCasingPolyline)?.isPair == true
            })
            map.removeAnnotations(map.annotations.filter { $0 is EndpointAnnotation })
            if route == nil { c.zoomedPairID = nil }   // 戻ってきた時にもう一度ルート全体に合わせる
            if let route {
                var all: [MKMapPoint] = []
                // 最短＝細いグレー。先に敷いて、日陰ルートを上に重ねる
                if let sp = route.shortest {
                    var coords = sp.coordinates
                    if coords.count >= 2 {
                        let line = ShortestPolyline(coordinates: &coords, count: coords.count)
                        map.addOverlay(line, level: .aboveRoads)
                        all.append(contentsOf: coords.map(MKMapPoint.init))
                    }
                }
                // 日陰ルート＝太い線を、日陰／日なたで塗り分け
                if let sh = route.shady {
                    let pts = sh.shade_points ?? []
                    var casing = pts.isEmpty ? sh.coordinates : pts.map(\.coordinate)
                    if casing.count >= 2 {
                        let cas = RouteCasingPolyline(coordinates: &casing, count: casing.count)
                        cas.isPair = true
                        map.addOverlay(cas, level: .aboveRoads)
                        let lines = RoutePolyline.split(shadePoints: pts, fallback: sh.coordinates)
                        lines.forEach { $0.isPair = true }
                        map.addOverlays(lines, level: .aboveRoads)
                        all.append(contentsOf: casing.map(MKMapPoint.init))
                    }
                }
                if let f = route.from {
                    map.addAnnotation(EndpointAnnotation(
                        coordinate: .init(latitude: f.lat, longitude: f.lon), label: "発", title: "出発地"))
                }
                if let t = route.to {
                    map.addAnnotation(EndpointAnnotation(
                        coordinate: .init(latitude: t.lat, longitude: t.lon), label: "着", title: "目的地"))
                }
                if all.count >= 2, c.zoomedPairID != pairSig {
                    c.zoomedPairID = pairSig
                    // 幅0の MKMapRect を union しても広がらない（片方が empty 扱いで消える）。
                    // 最小最大を自分で取る。
                    var minX = all[0].x, maxX = all[0].x, minY = all[0].y, maxY = all[0].y
                    for p in all {
                        minX = min(minX, p.x); maxX = max(maxX, p.x)
                        minY = min(minY, p.y); maxY = max(maxY, p.y)
                    }
                    let rect = MKMapRect(x: minX, y: minY,
                                         width: max(maxX - minX, 1), height: max(maxY - minY, 1))
                    map.setVisibleMapRect(rect, edgePadding: .init(top: 150, left: 48, bottom: 330, right: 48),
                                          animated: true)
                }
            }
        }

        // ルート（コースが変わったとき、または日向日陰の塗り分けが変わったときに引き直す）
        let routeSig = (course?.id ?? "-") + "/" + (course?.shadeSignature ?? "-")
        if c.routeSignature != routeSig {
            map.removeOverlays(map.overlays.filter {
                ($0 as? RoutePolyline)?.isPair == false || ($0 as? RouteCasingPolyline)?.isPair == false
            })
            map.removeAnnotations(map.annotations.filter { $0 is SpotAnnotation })
            if let course {
                // 白い縁取りを下に敷く（グレーの地図と影の上でも線が読めるように）
                map.addOverlays(course.routeCasing(), level: .aboveRoads)
                map.addOverlays(course.routeOverlays(), level: .aboveRoads)
                map.addAnnotations(course.spotAnnotations())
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
            c.applySelection(on: map)
            c.routeSignature = routeSig
        }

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
        var shadowSignature: String = "init"
        var routeSignature: String? = "init"
        var zoomedCourseID: String? = nil
        var selected: Int = -1
        var shadowOverlay: ShadowOverlay? = nil
        var pairSignature: String = "init"
        var zoomedPairID: String? = nil
        init(_ parent: MapScreen) { self.parent = parent }

        func applySelection(on map: MKMapView) {
            for case let a as SpotAnnotation in map.annotations {
                (map.view(for: a) as? SpotPinView)?.applySelection(a.covers.contains(selected))
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard mapView.bounds.width > 50 else { return }
            parent.onVisibleRectChange(mapView.visibleMapRect)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let shadow = overlay as? ShadowOverlay {
                return ShadowRenderer(overlay: shadow)
            }
            if let short = overlay as? ShortestPolyline {
                let r = MKPolylineRenderer(polyline: short)
                r.strokeColor = UIColor(white: 0.42, alpha: 0.95)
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
        }
    }
}

// MARK: - 影（1 枚の CGPath を 1 個の overlay で塗る）

/// 影ぜんぶを 1 枚の白黒画像として持つ overlay。
final class ShadowOverlay: NSObject, MKOverlay {
    let mask: CGImage
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }
    init(mask: CGImage, mapRect: MKMapRect) {
        self.mask = mask
        self.boundingMapRect = mapRect
    }
}

final class ShadowRenderer: MKOverlayRenderer {
    nonisolated(unsafe) static var drawLogs = 0

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let tD = CFAbsoluteTimeGetCurrent()
        guard let shadow = overlay as? ShadowOverlay else { return }
        let r = rect(for: shadow.boundingMapRect)
        guard r.width > 0, r.height > 0 else { return }
        context.saveGState()
        // MapKit の描画文脈は y が下向き（map point と同じ）。CGImage は下から積まれるので、
        // 画像を置く矩形の中で上下を返してから切り抜く（返さないと影が南北逆に出る）。
        context.translateBy(x: 0, y: r.midY * 2)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: r, mask: shadow.mask)
        context.setFillColor(Theme.shadowFillUI.cgColor)
        context.fill(r)
        context.restoreGState()
        if Self.drawLogs < 8 {
            Self.drawLogs += 1
            Perf.log(String(format: "影の描画 1タイル %.1fms", (CFAbsoluteTimeGetCurrent() - tD) * 1000))
        }
    }
}

/// 種類で描き分けるための印
final class ShortestPolyline: MKPolyline {}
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
    /// 日陰の区間か（nil＝塗り分けの情報が無い＝一色で引く）
    var isShade: Bool? = nil
    /// 2点間モードの線か
    var isPair = false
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
    /// 日向日陰の塗り分けが変わったかを見るための指紋
    var shadeSignature: String {
        guard let pts = shade_points, !pts.isEmpty else { return "plain" }
        var bits = 0
        for (i, p) in pts.enumerated() where p.shade { bits &+= (i &+ 1) }
        return "\(pts.count)-\(bits)"
    }

    /// ピンを作る。ループ（最後のスポットが最初と同じ地点）なら 1 本にまとめる。
    func spotAnnotations() -> [SpotAnnotation] {
        guard !spots.isEmpty else { return [] }
        let last = spots.count - 1
        let isLoop = last > 0
            && CourseRepository.meters(spots[0].lat, spots[0].lon, spots[last].lat, spots[last].lon) < 40
        var out: [SpotAnnotation] = []
        for (i, s) in spots.enumerated() {
            if isLoop && i == last { continue }
            let covers = (isLoop && i == 0) ? [0, last] : [i]
            out.append(SpotAnnotation(spot: s, index: i, covers: covers,
                                      isStartGoal: isLoop && i == 0))
        }
        return out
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
        RoutePolyline.split(shadePoints: shade_points ?? [], fallback: coordinates)
    }
}

extension RoutePolyline {
    /// 日陰／日なたの切り替わりで線を切り、区間ごとに色を変えられる形にする。
    /// 点ごとにピンを立てると 100 個のピンが並んで地図が読めなくなるので、線の色分けにしている。
    static func split(shadePoints pts: [ShadePoint],
                      fallback: [CLLocationCoordinate2D]) -> [RoutePolyline] {
        if pts.count >= 2 {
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
        var coords = fallback
        guard coords.count >= 2 else { return [] }
        return [RoutePolyline(coordinates: &coords, count: coords.count)]
    }
}
