import SwiftUI
import SceneKit
import CoreLocation
import MapKit

/// 3D に描くルート1本。日陰／日なたで塗り分ける。
struct Scene3DRoute: Equatable {
    /// (地点, その地点が日陰か)
    var points: [(coordinate: CLLocationCoordinate2D, shade: Bool)]

    static func == (l: Scene3DRoute, r: Scene3DRoute) -> Bool {
        guard l.points.count == r.points.count else { return false }
        for i in 0..<l.points.count {
            if l.points[i].shade != r.points[i].shade { return false }
            if l.points[i].coordinate.latitude != r.points[i].coordinate.latitude { return false }
            if l.points[i].coordinate.longitude != r.points[i].coordinate.longitude { return false }
        }
        return true
    }

    /// `shadePoints` があればそれ（日陰の塗り分けつき）、無ければ経路を一色で。
    init?(leg: RouteComparison.Leg?) {
        guard let leg else { return nil }
        if let sp = leg.shadePoints, sp.count >= 2 {
            points = sp.map { ($0.coordinate, $0.shade) }
        } else {
            guard leg.coordinates.count >= 2 else { return nil }
            points = leg.coordinates.map { ($0, false) }
        }
    }

    init?(course: Course?) {
        guard let course else { return nil }
        if let sp = course.shade_points, sp.count >= 2 {
            points = sp.map { ($0.coordinate, $0.shade) }
        } else {
            let c = course.coordinates
            guard c.count >= 2 else { return nil }
            points = c.map { ($0, false) }
        }
    }

    /// 2点間の「日陰ルート」が取れていればそれを、無ければ散歩コースを描く。
    static func from(course: Course?, route: RouteComparison?) -> Scene3DRoute? {
        Scene3DRoute(leg: route?.shade) ?? Scene3DRoute(course: course)
    }
}

/// 3D 画面の表示状態と実測値。
final class Scene3DStats: ObservableObject {
    @Published var fps: Double = 0
    @Published var firstFrameMs: Double = 0
    @Published var sourceLabel: String = "—"
    @Published var sunAltitude: Double = 0
    @Published var canUseBakedLighting = false
    @Published var bakedLightingStatus: String?
}

/// **PLATEAU の建物を立ち上げて、本物の太陽の向きで影を落とす 3D 画面。**
///
/// 2D の地図（`MapScreen`）は影を白黒の画像に焼いて平面に貼っている。
/// こちらは高さをそのまま使って立体にし、`SCNLight` の平行光で影を落とす。
/// 時刻スライダーを動かすと**光の向きだけ**が変わる（建物は組み直さない）ので、
/// 影が指に追いてくる。
///
/// 画面に繋ぐのは1行:
/// ```swift
/// Scene3DView(center: location.coordinate,
///             route: Scene3DRoute.from(course: course, comparison: comparison))
/// ```
struct Scene3DView: View {
    /// 既定は会場（麻布台ヒルズ）
    static let venue = CLLocationCoordinate2D(latitude: 35.6626, longitude: 139.7414)

    var center: CLLocationCoordinate2D = Scene3DView.venue
    var route: Scene3DRoute? = nil
    /// 何m四方ぶんの建物を立ち上げるか（実測で 700m に決めた）
    var radiusMeters: Double = 800
    /// 立ち上げる棟数の上限（実測で決めた。表は `Scene3DGeometry` の解説）
    var buildingLimit: Int = 6000

    @State private var hour: Double = Scene3DView.initialHour()
    @State private var bakedLighting = false
    @StateObject private var stats = Scene3DStats()

    var body: some View {
        ZStack(alignment: .top) {
            Scene3DContainer(center: center, route: route, hour: hour, bakedLighting: bakedLighting,
                             radiusMeters: radiusMeters, buildingLimit: buildingLimit,
                             stats: stats)
                .ignoresSafeArea()
                .accessibilityLabel("建物の3D表示")
                .accessibilityValue(voiceOverValue)

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    header
                    controls
                }
                .background(.regularMaterial)
            }
        }
        .background(Theme.surface)
    }

    // MARK: - 表示情報

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Theme.ink)
                Text(stats.sourceLabel)
                    .font(.caption)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(stats.fps > 0 ? "\(Int(stats.fps.rounded())) fps" : "—")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                Text(isNight ? "太陽は地平線の下"
                             : "太陽高度 \(Int(stats.sunAltitude.rounded()))°")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 下のスライダー（2D 画面と同じ 5〜19時・15分刻み）

    private var controls: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("時刻")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                Text(timeLabel)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("1本指で回す・2本指で寄せる")
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Slider(value: $hour, in: 5...19, step: 0.25)
                .tint(Color(white: 0.45))
                .accessibilityLabel("時刻")
                .accessibilityValue(timeLabel)
                .accessibilityHint("動かすと建物の影が動きます")
            if stats.canUseBakedLighting {
                Toggle("ベイク済み照明", isOn: $bakedLighting)
                    .font(.subheadline)
                    .controlSize(.small)
            }
            if bakedLighting, let status = stats.bakedLightingStatus {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Text(CreditsView.mapAttribution)
                .font(.caption2)
                .foregroundStyle(Color(white: 0.45))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var isNight: Bool { stats.sunAltitude <= 0 }
    /// 2D の `ShadowEngine` と同じ境目（高度 3° 以下は影が長すぎて意味がない）
    private var isLowSun: Bool { stats.sunAltitude > 0 && stats.sunAltitude <= 3 }

    private var headline: String {
        if isNight { return "夜です" }
        if isLowSun { return "日没前後でどこも日陰" }
        return "影は \(timeLabel) の太陽の向き"
    }

    private var timeLabel: String {
        let h = Int(hour), m = Int((hour - Double(h)) * 60)
        return String(format: "%d:%02d", h, m)
    }

    private var voiceOverValue: String {
        if isNight { return "\(timeLabel)は夜間です。影はありません" }
        if isLowSun { return "\(timeLabel)は日没前後で、どこも日陰です" }
        return "\(timeLabel)、太陽高度\(Int(stats.sunAltitude.rounded()))度。\(stats.sourceLabel)"
    }

    private static func initialHour() -> Double {
        // スクリーンショットと発表用。`-hour 17.5` で始まりの時刻を指定できる
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-hour"), i + 1 < args.count,
           let h = Double(args[i + 1]) {
            return min(19, max(5, h))
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let c = cal.dateComponents([.hour, .minute], from: Date())
        let h = Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60
        return min(19, max(5, (h * 4).rounded() / 4))
    }

    static func date(for hour: Double) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let h = Int(hour), m = Int((hour - Double(h)) * 60)
        return cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
    }
}

// MARK: - SceneKit

struct Scene3DContainer: UIViewRepresentable {
    let center: CLLocationCoordinate2D
    let route: Scene3DRoute?
    let hour: Double
    let bakedLighting: Bool
    let radiusMeters: Double
    let buildingLimit: Int
    let stats: Scene3DStats

    func makeCoordinator() -> Scene3DCoordinator {
        Scene3DCoordinator(center: center, radiusMeters: radiusMeters,
                           buildingLimit: buildingLimit, stats: stats)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        context.coordinator.attach(to: view)
        context.coordinator.setRoute(route)
        context.coordinator.setSun(date: Scene3DView.date(for: hour))
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.setSun(date: Scene3DView.date(for: hour))
        context.coordinator.setRoute(route)
        context.coordinator.setBakedLighting(bakedLighting)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Scene3DCoordinator) {
        coordinator.cancelBuildingLoad()
    }
}

final class Scene3DCoordinator: NSObject, SCNSceneRendererDelegate {
    private let frame: Scene3DFrame
    private let center: CLLocationCoordinate2D
    private let radiusMeters: Double
    private let buildingLimit: Int
    private let stats: Scene3DStats

    private let scene = SCNScene()
    private let sunNode = SCNNode()
    private let ambientNode = SCNNode()
    private let cameraNode = SCNNode()
    private let groundNode = SCNNode()
    private var buildingsNode: SCNNode?
    private var buildingLoad: Task<Void, Never>?
    private let bakedLightingNode = SCNNode()
    private var bakedLightingLoad: Task<Void, Never>?
    private var bakedLightingEnabled = false
    private var routeNode: SCNNode?
    private var currentRoute: Scene3DRoute?
    private weak var view: SCNView?

    /// fps（1秒ぶんの平均。0.5 秒ごとに出す）
    private var frames = 0
    private var windowStart: CFTimeInterval = 0
    private var attachedAt = CFAbsoluteTimeGetCurrent()
    private var reportedFirstFrame = false

    /// `-bench3d` 用。時刻を端から端まで1フレーム1段で動かして fps を測る
    private var bench: Bench?

    init(center: CLLocationCoordinate2D, radiusMeters: Double, buildingLimit: Int,
         stats: Scene3DStats) {
        self.center = center
        self.radiusMeters = radiusMeters
        self.buildingLimit = buildingLimit
        self.stats = stats
        self.frame = Scene3DFrame(center: center)
        super.init()
    }

    // MARK: - 組み立て

    func attach(to view: SCNView) {
        self.view = view
        attachedAt = CFAbsoluteTimeGetCurrent()

        scene.background.contents = UIColor(red: 0.80, green: 0.86, blue: 0.93, alpha: 1)
        buildGround()
        buildLights()
        buildCamera(in: view)
        buildBundledBuildings()
        bakedLightingNode.isHidden = true
        scene.rootNode.addChildNode(bakedLightingNode)

        view.scene = scene
        view.pointOfView = cameraNode
        view.allowsCameraControl = true           // 1本指で回す・2本指で寄せる
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.defaultCameraController.target = SCNVector3Zero
        view.antialiasingMode = .multisampling2X
        view.isPlaying = true
        view.rendersContinuously = true           // 影が指に追いてくるように毎フレーム描く
        view.delegate = self
        view.preferredFramesPerSecond = 60
        view.backgroundColor = UIColor(red: 0.80, green: 0.86, blue: 0.93, alpha: 1)

        if ProcessInfo.processInfo.arguments.contains("-bench3d") {
            bench = Bench()
        }
        if bench == nil, !ProcessInfo.processInfo.arguments.contains("-scnshape"), RegionalAPI.isEnrolled {
            loadRegionalBuildings()
        }
    }

    private func buildGround() {
        // 地面は1枚。影を受けるだけなので板で足りる。
        // **広げすぎない**（影の投影範囲を自動にしていた時、この板の大きさに合わせて
        // 影のマップが伸びきって、影が1枚も出なくなった）
        // 影の投影は下で自分で固定するので、地面は広くしてよい（端が空と切れて見えない）
        let side = CGFloat(radiusMeters * 14)
        let plane = SCNPlane(width: side, height: side)
        plane.materials = [Scene3DGeometry.groundMaterial()]
        groundNode.geometry = plane
        groundNode.eulerAngles.x = -.pi / 2
        groundNode.name = "ground"
        groundNode.castsShadow = false
        scene.rootNode.addChildNode(groundNode)
    }

    private func buildLights() {
        let sun = SCNLight()
        sun.type = .directional
        sun.intensity = 1150
        sun.temperature = 5600
        sun.castsShadow = true
        // 影の付け方。`.deferred` は画面の後処理で乗せる方式。
        // `-forwardshadow` を付けると `.forward` になる（比較用）
        sun.shadowMode = ProcessInfo.processInfo.arguments.contains("-forwardshadow")
            ? .forward : .deferred
        sun.shadowColor = UIColor(white: 0.05, alpha: 0.55)
        sun.shadowRadius = 2.5
        sun.shadowSampleCount = 8
        sun.shadowMapSize = CGSize(width: 2048, height: 2048)
        // **自動の投影に任せない。** 任せると地面の板（数km四方）まで覆おうとして
        // 影のマップが伸びきり、実測で影が1枚も出なかった。
        // 見せたい範囲（半径 radiusMeters）だけを覆う平行投影に自分で固定する。
        sun.automaticallyAdjustsShadowProjection = false
        sun.orthographicScale = CGFloat(radiusMeters * 1.15)
        sun.zNear = 1
        sun.zFar = CGFloat(radiusMeters * 8)
        sunNode.light = sun
        sunNode.name = "sun"
        scene.rootNode.addChildNode(sunNode)

        let amb = SCNLight()
        amb.type = .ambient
        amb.intensity = 560
        amb.color = UIColor(red: 0.72, green: 0.80, blue: 0.92, alpha: 1)   // 空の照り返し
        ambientNode.light = amb
        scene.rootNode.addChildNode(ambientNode)
    }

    private func buildCamera(in view: SCNView) {
        let cam = SCNCamera()
        cam.fieldOfView = 55
        cam.zNear = 1
        cam.zFar = Double(radiusMeters * 12)
        cam.wantsHDR = false
        cameraNode.camera = cam
        // 南西の斜め上から見下ろす。真上からの平面図にはしない（それは 2D 画面の仕事）
        // 真昼の影は北へ伸びるので、**北西から見下ろす**と影がこちらを向く。
        // 南から見ると影が建物の裏に隠れて「おお」にならない（実際に並べて見比べた）
        let dist = Float(radiusMeters * 1.5)
        let elev: Float = 38 * .pi / 180
        let azim: Float = 325 * .pi / 180          // 北から時計回り
        cameraNode.position = SCNVector3(dist * cos(elev) * sin(azim),
                                         dist * sin(elev),
                                         -dist * cos(elev) * cos(azim))
        cameraNode.look(at: SCNVector3(0, 70, 0))
        scene.rootNode.addChildNode(cameraNode)
    }

    private var buildingBounds: RegionalAPI.BBox {
        let dLat = radiusMeters / 111_320.0
        let dLon = radiusMeters / (111_320.0 * cos(center.latitude * .pi / 180))
        return RegionalAPI.BBox(west: center.longitude - dLon, south: center.latitude - dLat,
                                east: center.longitude + dLon, north: center.latitude + dLat)
    }

    private func buildBundledBuildings() {
        guard let store = CourseRepository.shared.buildingStore else {
            Perf.log("Scene3D: 建物データが読めません")
            return
        }
        // 影の伸びは 3D 側（光）で付けるので、ここでは「見える範囲」だけ引く
        let bbox = buildingBounds
        let idx = store.indices(visibleLat: bbox.south...bbox.north, visibleLon: bbox.west...bbox.east,
                                latPerHeight: 0, lonPerHeight: 0, heightCap: 0,
                                minHeight: 0, limit: buildingLimit)
        let mode: Scene3DGeometry.Mode =
            ProcessInfo.processInfo.arguments.contains("-scnshape") ? .scnShape : .mergedMesh
        let (node, s) = Scene3DGeometry.buildingsNode(store: store, indices: idx,
                                                      frame: frame, mode: mode)
        scene.rootNode.addChildNode(node)
        buildingsNode = node
        DispatchQueue.main.async { [stats] in
            stats.sourceLabel = Scene3DSource.bundledPlateau(buildings: s.buildings).label
        }
    }

    private func loadRegionalBuildings() {
        buildingLoad = Task { @MainActor [weak self, bbox = buildingBounds, frame] in
            do {
                let result = try await Scene3DRemoteMesh.load(bbox: bbox, frame: frame)
                try Task.checkCancellation()
                guard let self else { return }
                self.buildingsNode?.removeFromParentNode()
                self.scene.rootNode.addChildNode(result.node)
                self.buildingsNode = result.node
                self.stats.sourceLabel = Scene3DSource.regionalUSDZ(tiles: result.tiles).label
                self.stats.canUseBakedLighting = true
            } catch {
                if !Task.isCancelled {
                    Perf.log("Scene3D: USDZ を読み込めませんでした（\(error.localizedDescription)）")
                }
            }
        }
    }

    func cancelBuildingLoad() {
        buildingLoad?.cancel()
        bakedLightingLoad?.cancel()
    }

    func setBakedLighting(_ enabled: Bool) {
        guard bakedLightingEnabled != enabled else { return }
        bakedLightingEnabled = enabled
        bakedLightingLoad?.cancel()
        if !enabled { bakedLightingNode.childNodes.forEach { $0.removeFromParentNode() } }
        updateBakedLightingVisibility()
        guard enabled else { return }

        bakedLightingLoad = Task { @MainActor [weak self, bbox = buildingBounds, frame] in
            self?.stats.bakedLightingStatus = "ベイク済み照明を確認中…"
            do {
                let (slot, tiles) = try await Scene3DBakedLighting.catalog(bbox: bbox)
                let label = Self.bakedLightingTimeLabel(slot)
                for (index, tile) in tiles.enumerated() {
                    try Task.checkCancellation()
                    if index > 0 { try await Task.sleep(for: Scene3DBakedLighting.tileRefillInterval) }
                    do {
                        let node = try await Self.loadBakedTile(tile, slot: slot, frame: frame)
                        try Task.checkCancellation()
                        self?.bakedLightingNode.addChildNode(node)
                        self?.updateBakedLightingVisibility()
                    } catch {
                        try Task.checkCancellation()
                        Perf.log("Scene3D: 照明タイル \(tile.tile) を読み込めませんでした（\(error)）")
                    }
                    let loaded = self?.bakedLightingNode.childNodes.count ?? 0
                    self?.stats.bakedLightingStatus = "\(label)・\(loaded)/\(tiles.count)タイル"
                }
                if self?.bakedLightingNode.childNodes.isEmpty == true {
                    self?.stats.bakedLightingStatus = "ベイク済み照明を取得できませんでした"
                }
            } catch {
                if !Task.isCancelled {
                    self?.stats.bakedLightingStatus = "ベイク済み照明を取得できませんでした"
                    Perf.log("Scene3D: ベイク済み照明を読み込めませんでした（\(error)）")
                }
            }
        }
    }

    private func updateBakedLightingVisibility() {
        bakedLightingNode.isHidden = !bakedLightingEnabled
        let loaded = Set(bakedLightingNode.childNodes.compactMap(\.name))
        // 配信される地面メッシュは y = -0.4 m。同梱の平面を下げて隠さないようにする。
        groundNode.position.y = bakedLightingEnabled && !loaded.isEmpty ? -0.45 : 0
        buildingsNode?.childNodes.forEach { tile in
            tile.isHidden = bakedLightingEnabled && tile.name.map(loaded.contains) == true
        }
    }

    private static func loadBakedTile(_ tile: RegionalAPI.LightingCatalog.Tile, slot: String,
                                      frame: Scene3DFrame) async throws -> SCNNode {
        do {
            return try await Scene3DBakedLighting.load(tile, slot: slot, frame: frame)
        } catch let failure as RegionalAPI.Failure where failure.status == 429 {
            try await Task.sleep(for: Scene3DBakedLighting.tileRefillInterval)
            return try await Scene3DBakedLighting.load(tile, slot: slot, frame: frame)
        }
    }

    private static func bakedLightingTimeLabel(_ slot: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let date = formatter.date(from: slot) else { return slot }
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "M/d HH:mm 'JST'"
        return formatter.string(from: date)
    }

    // MARK: - 太陽

    func setSun(date: Date) {
        let sun = SolarPosition.at(date: date, latitude: center.latitude, longitude: center.longitude)
        let alt = sun.altitudeDeg
        if stats.sunAltitude != alt {
            DispatchQueue.main.async { self.stats.sunAltitude = alt }
        }
        let night = alt <= 0
        // 2D の `ShadowEngine` と同じ境目。高度 3° 以下は影が数km伸びて、
        // 投影の枠を広げても必ずどこかで切れる（実測・16:00 で横縞になった）。
        // 「日没前後でどこも日陰」として影を出さないのが 2D 画面とも揃う
        let lowSun = alt <= 3

        sunNode.isHidden = night
        sunNode.light?.castsShadow = !lowSun
        if !night {
            let a = alt * .pi / 180
            let z = sun.azimuthDeg * .pi / 180
            // 太陽のある向き（x 東・y 上・z 南）。北は -z
            let dir = SCNVector3(Float(cos(a) * sin(z)), Float(sin(a)), Float(-cos(a) * cos(z)))
            let dist = Float(radiusMeters * 3)
            // 影が伸びる向き（水平）。低い太陽ほど影が長いので、
            // 影を写す枠（平行投影）の中心を**影の側へずらす**。
            // 中心を街の真ん中に置いたままだと、枠の手前側が空いているのに
            // 伸びた影の先が枠から出てぶつ切りになる（16:00 で横縞に見えた）
            let t0 = min(1, max(0, Float(alt) / 25))
            let hLen = (dir.x * dir.x + dir.z * dir.z).squareRoot()
            let shift = Float(radiusMeters) * (1 - t0) * 1.2
            let target = hLen > 0.001
                ? SCNVector3(-dir.x / hLen * shift, 0, -dir.z / hLen * shift)
                : SCNVector3Zero
            sunNode.position = SCNVector3(dir.x * dist + target.x, dir.y * dist, dir.z * dist + target.z)
            sunNode.look(at: target)
            // 低い太陽は弱く、赤く（夕方の見た目）
            let t = min(1, max(0, Float(alt) / 25))
            sunNode.light?.intensity = CGFloat(380 + 900 * t)
            sunNode.light?.temperature = CGFloat(2600 + 3200 * Double(t))
            // 太陽が低いほど影が長い。投影の範囲を固定にすると、夕方の長い影が
            // 途中でぶつ切りになる（実測・16:00 で切れた）。低い時だけ広げる。
            // 広げるとマップの1テクセルが粗くなるので、上限は半径の 2.5 倍まで
            sunNode.light?.orthographicScale = CGFloat(radiusMeters * Double(1.15 + 1.35 * (1 - t)))
        }

        // 夜は空も地面も沈める（「夜です」が見た目で分かるように）
        let bg: UIColor = night
            ? UIColor(red: 0.06, green: 0.08, blue: 0.16, alpha: 1)
            : UIColor(red: 0.80, green: 0.86, blue: 0.93, alpha: 1)
        scene.background.contents = bg
        view?.backgroundColor = bg
        ambientNode.light?.intensity = night ? 150 : 560
        ambientNode.light?.color = night
            ? UIColor(red: 0.30, green: 0.36, blue: 0.60, alpha: 1)
            : UIColor(red: 0.72, green: 0.80, blue: 0.92, alpha: 1)
    }

    // MARK: - ルート

    func setRoute(_ route: Scene3DRoute?) {
        if route == currentRoute { return }
        currentRoute = route
        routeNode?.removeFromParentNode()
        routeNode = nil
        guard let route, route.points.count >= 2 else { return }
        let node = Self.makeRouteNode(route: route, frame: frame)
        scene.rootNode.addChildNode(node)
        routeNode = node
    }

    /// ルートを地面のすぐ上の帯で描く。日陰＝濃い青／日なた＝薄い青（2D 画面と同じ考え）。
    private static func makeRouteNode(route: Scene3DRoute, frame: Scene3DFrame) -> SCNNode {
        let container = SCNNode()
        container.name = "route"
        let width: Float = 7      // m
        let y: Float = 1.2        // 地面に埋まらない高さ

        var shadePos: [Float] = [], shadeIdx: [UInt32] = []
        var sunPos: [Float] = [], sunIdx: [UInt32] = []

        for i in 0..<(route.points.count - 1) {
            let (x0, z0) = frame.xz(route.points[i].coordinate)
            let (x1, z1) = frame.xz(route.points[i + 1].coordinate)
            let dx = x1 - x0, dz = z1 - z0
            let len = (dx * dx + dz * dz).squareRoot()
            guard len > 0.01 else { continue }
            // 線に直角な向き（幅を持たせる）
            let px = -dz / len * width / 2, pz = dx / len * width / 2
            let shaded = route.points[i].shade
            let o = UInt32((shaded ? shadePos.count : sunPos.count) / 3)
            let quad: [Float] = [x0 - px, y, z0 - pz, x0 + px, y, z0 + pz,
                                 x1 + px, y, z1 + pz, x1 - px, y, z1 - pz]
            let tris: [UInt32] = [o, o + 1, o + 2, o, o + 2, o + 3]
            if shaded { shadePos += quad; shadeIdx += tris } else { sunPos += quad; sunIdx += tris }
        }

        func ribbon(_ pos: [Float], _ idx: [UInt32], color: UIColor) -> SCNNode? {
            guard !idx.isEmpty else { return nil }
            let src = SCNGeometrySource(data: Data(bytes: pos, count: pos.count * 4),
                                        semantic: .vertex, vectorCount: pos.count / 3,
                                        usesFloatComponents: true, componentsPerVector: 3,
                                        bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let el = SCNGeometryElement(data: Data(bytes: idx, count: idx.count * 4),
                                        primitiveType: .triangles,
                                        primitiveCount: idx.count / 3, bytesPerIndex: 4)
            let geo = SCNGeometry(sources: [src], elements: [el])
            let m = SCNMaterial()
            m.lightingModel = .constant          // 影に飲まれず常に同じ色で見える
            m.diffuse.contents = color
            m.isDoubleSided = true
            m.writesToDepthBuffer = true
            geo.materials = [m]
            let n = SCNNode(geometry: geo)
            n.castsShadow = false
            return n
        }

        if let n = ribbon(shadePos, shadeIdx, color: Theme.routeShadeUI) { container.addChildNode(n) }
        if let n = ribbon(sunPos, sunIdx, color: Theme.routeSunUI) { container.addChildNode(n) }

        // 出発と到着に印（3D だと線の端が分からないので）
        for (i, c) in [(0, route.points.first!.coordinate), (1, route.points.last!.coordinate)] {
            let (x, z) = frame.xz(c)
            let cyl = SCNCylinder(radius: 5, height: 26)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = i == 0 ? Theme.routeBlueUI : UIColor(white: 0.15, alpha: 1)
            cyl.materials = [m]
            let n = SCNNode(geometry: cyl)
            n.position = SCNVector3(x, 13, z)
            n.castsShadow = false
            container.addChildNode(n)
        }
        return container
    }

    // MARK: - fps の実測

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        if !reportedFirstFrame {
            reportedFirstFrame = true
            let ms = (CFAbsoluteTimeGetCurrent() - attachedAt) * 1000
            DispatchQueue.main.async { self.stats.firstFrameMs = ms }
            Perf.log(String(format: "Scene3D: 最初の絵まで %.0fms", ms))
            windowStart = time
        }
        frames += 1
        if time - windowStart >= 0.5 {
            let fps = Double(frames) / (time - windowStart)
            frames = 0
            windowStart = time
            DispatchQueue.main.async { self.stats.fps = fps }
            bench?.sample(fps: fps)
        }
        if let b = bench { driveBench(b, time: time, renderer: renderer) }
    }

    /// `-bench3d` のときだけ。時刻スライダーとカメラ回しを機械で動かして fps を測る。
    private func driveBench(_ b: Bench, time: TimeInterval, renderer: SCNSceneRenderer) {
        switch b.phase {
        case .warmup:
            b.step += 1
            if b.step > 60 { b.next(.slider) }
        case .slider:
            // 5:00 → 19:00 を 0.25 刻みで1フレーム1段（= 2D 画面と同じ刻み）。
            // 1往復だと計測の窓が2つしか取れないので3往復する
            let h = 5.0 + Double(b.step % 57) * 0.25
            setSun(date: Scene3DView.date(for: min(19, h)))
            b.step += 1
            if b.step >= 57 * 3 { b.report("時刻スライダー 5:00→19:00 ×3"); b.next(.camera) }
        case .camera:
            // 真横に360°回す
            let a = Float(b.step) * 2 * .pi / 180
            let dist = Float(radiusMeters * 1.25)
            let elev: Float = 32 * .pi / 180
            cameraNode.position = SCNVector3(dist * cos(elev) * sin(a),
                                             dist * sin(elev),
                                             -dist * cos(elev) * cos(a))
            cameraNode.look(at: SCNVector3(0, 40, 0))
            b.step += 1
            if b.step > 180 { b.report("カメラ 360°回転"); b.next(.done) }
        case .done:
            break
        }
    }

    /// 計測の進み具合
    final class Bench {
        enum Phase { case warmup, slider, camera, done }
        var phase: Phase = .warmup
        var step = 0
        var samples: [Double] = []
        func next(_ p: Phase) { phase = p; step = 0; samples = [] }
        func sample(fps: Double) { if phase == .slider || phase == .camera { samples.append(fps) } }
        func report(_ label: String) {
            guard !samples.isEmpty else { Perf.log("Scene3D bench: \(label) 計測できていません"); return }
            let avg = samples.reduce(0, +) / Double(samples.count)
            Perf.log(String(format: "Scene3D bench: %@ 平均 %.1ffps 最低 %.1ffps (%d区間)",
                            label, avg, samples.min() ?? 0, samples.count))
        }
    }
}

#if DEBUG
#Preview("3D 日陰ビュー") {
    Scene3DView()
}
#endif
