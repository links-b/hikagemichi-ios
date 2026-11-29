import SwiftUI
import SceneKit
import CoreLocation

/// 経路 API の LineString を、その形を保ったまま 3D に重ねる。
struct Scene3DRoute: Equatable {
    enum Kind {
        case shade
        case course
    }

    let coordinates: [CLLocationCoordinate2D]
    let kind: Kind

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.coordinates.elementsEqual(rhs.coordinates) {
            $0.latitude == $1.latitude && $0.longitude == $1.longitude
        }
    }

    static func from(course: Course?, route: RouteComparison?) -> Self? {
        let coordinates = route != nil ? route?.shade?.coordinates : course?.coordinates
        guard let coordinates, coordinates.count >= 2 else { return nil }
        return Self(coordinates: coordinates, kind: route != nil ? .shade : .course)
    }
}

private enum Scene3DMode: String, CaseIterable {
    case plateau = "PLATEAU"
    case baked = "ベイク済み照明"
}

private struct Scene3DRequest: Equatable {
    let mode: Scene3DMode
    let slot: String?
    let retry: Int
}

private final class Scene3DStatus: ObservableObject {
    @Published var summary = "3D データを読み込み中…"
    @Published var issue: String?
    @Published var availableSlots: [String] = []
    @Published var canRetry = false
}

struct Scene3DView: View {
    var center: CLLocationCoordinate2D = LocationProvider.venue
    var route: Scene3DRoute? = nil
    var radiusMeters: Double = 800
    var modeSelection: Binding<ContentView.Mode>?

    @State private var mode: Scene3DMode = .plateau
    @State private var bakedSlot: String?
    @State private var retry = 0
    @StateObject private var status = Scene3DStatus()

    var body: some View {
        ZStack(alignment: .bottom) {
            Scene3DContainer(center: center, radiusMeters: radiusMeters, route: route,
                             request: Scene3DRequest(mode: mode, slot: mode == .baked ? bakedSlot : nil, retry: retry),
                             status: status)
                .ignoresSafeArea()
                .accessibilityLabel("建物の3D表示")

            VStack(alignment: .trailing, spacing: 8) {
                if let modeSelection {
                    ModeRail(mode: modeSelection)
                        .padding(.trailing, 16)
                }
                dataPanel
            }
        }
        .background(Theme.surface)
    }

    private var dataPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("3D データ", selection: $mode) {
                ForEach(Scene3DMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if mode == .baked, !status.availableSlots.isEmpty {
                Picker("公開スロット", selection: $bakedSlot) {
                    Text("最新公開").tag(nil as String?)
                    ForEach(status.availableSlots, id: \.self) { slot in
                        Text(Scene3DSlotFormatter.label(slot)).tag(Optional(slot))
                    }
                }
                .pickerStyle(.menu)
            }

            Text(status.summary)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            if let issue = status.issue {
                Text(issue)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
            }
            if status.canRetry {
                Button("取り直す") { retry += 1 }
                    .font(.footnote.weight(.semibold))
            }
            Text(CreditsView.mapAttribution)
                .font(.caption2)
                .foregroundStyle(Theme.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.regularMaterial)
    }
}

private enum Scene3DSlotFormatter {
    static func label(_ slot: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let date = formatter.date(from: slot) else { return slot }
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "M/d HH:mm 'JST'"
        return formatter.string(from: date)
    }
}

private struct Scene3DContainer: UIViewRepresentable {
    let center: CLLocationCoordinate2D
    let radiusMeters: Double
    let route: Scene3DRoute?
    let request: Scene3DRequest
    let status: Scene3DStatus

    func makeCoordinator() -> Scene3DCoordinator {
        Scene3DCoordinator(center: center, radiusMeters: radiusMeters, status: status)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.setRoute(route)
        context.coordinator.setRequest(request)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Scene3DCoordinator) {
        coordinator.cancelLoad()
    }
}

@MainActor
private final class Scene3DCoordinator {
    private let frame: Scene3DFrame
    private let radiusMeters: Double
    private let status: Scene3DStatus
    private let scene = SCNScene()
    private let assets = SCNNode()
    private let budget = RegionalAssetBudget.shared
    private let detachedTiles = NSCache<NSString, SCNNode>()
    private weak var view: SCNView?
    private var viewportObserver: Timer?
    private var viewport: Scene3DViewport?
    private var activeRequest: Scene3DRequest?
    private var load: Task<Void, Never>?
    private var loadedTiles: [String: LoadedTile] = [:]
    private var lightingSlots: [String]?
    private var routeNode: SCNNode?
    private var currentRoute: Scene3DRoute?

    private struct LoadedTile {
        let tile: Scene3DTile
        let node: SCNNode
    }

    private struct TileResult {
        let tile: Scene3DTile
        let result: Result<Scene3DTilePayload, Error>
    }

    init(center: CLLocationCoordinate2D, radiusMeters: Double, status: Scene3DStatus) {
        frame = Scene3DFrame(center: center)
        self.radiusMeters = radiusMeters
        self.status = status
        detachedTiles.countLimit = 20
        detachedTiles.totalCostLimit = 48 * 1_048_576
    }

    func attach(to view: SCNView) {
        scene.background.contents = UIColor(red: 0.80, green: 0.86, blue: 0.93, alpha: 1)
        scene.rootNode.addChildNode(assets)

        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 55
        camera.zNear = 1
        camera.zFar = radiusMeters * 12
        cameraNode.camera = camera
        let distance = Float(radiusMeters * 1.5)
        let elevation: Float = 38 * .pi / 180
        let azimuth: Float = 325 * .pi / 180
        cameraNode.position = SCNVector3(distance * cos(elevation) * sin(azimuth),
                                         distance * sin(elevation),
                                         -distance * cos(elevation) * cos(azimuth))
        cameraNode.look(at: SCNVector3(0, 70, 0))
        scene.rootNode.addChildNode(cameraNode)

        view.scene = scene
        view.pointOfView = cameraNode
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.defaultCameraController.target = SCNVector3Zero
        view.defaultCameraController.minimumVerticalAngle = 5
        view.defaultCameraController.maximumVerticalAngle = 80
        view.cameraControlConfiguration.allowsTranslation = false
        view.cameraControlConfiguration.autoSwitchToFreeCamera = false
        view.antialiasingMode = .multisampling2X

        self.view = view
        let observer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.observeViewport() }
        }
        viewportObserver = observer
        RunLoop.main.add(observer, forMode: .common)
    }

    func setRequest(_ request: Scene3DRequest) {
        guard activeRequest != request else { return }
        if activeRequest?.mode != request.mode || activeRequest?.slot != request.slot {
            discardTiles()
        }
        if activeRequest?.mode != request.mode || activeRequest?.retry != request.retry {
            lightingSlots = nil
        }
        activeRequest = request
        scheduleLoad(debounce: false)
    }

    private func observeViewport() {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let next = Scene3DViewport(view: view)
        let changed = next != viewport
        viewport = next
        if changed { scheduleLoad(debounce: true) }
    }

    private func scheduleLoad(debounce: Bool) {
        let previous = load
        previous?.cancel()
        guard let request = activeRequest else { return }
        let viewport = self.viewport
        load = Task { [weak self] in
            // Drain the previous group before starting new tile workers.
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(350)) }
                guard let viewport else {
                    self.discardTiles()
                    self.status.summary = "カメラの表示範囲を確認中…"
                    self.status.issue = nil
                    self.status.canRetry = false
                    return
                }
                try await self.loadViewport(viewport, request: request)
            } catch {
                guard !Task.isCancelled else { return }
                self.status.summary = self.loadedTiles.isEmpty
                    ? "チームAPIの3Dデータを表示できません"
                    : "表示範囲の更新ができません（\(self.loadedTiles.count)タイル読み込み済み）"
                self.status.issue = Self.description(error)
                self.status.canRetry = true
            }
        }
    }

    private func loadViewport(_ viewport: Scene3DViewport, request: Scene3DRequest) async throws {
        let revision = RegionalAPI.configurationRevision
        let bounds = frame.bounds(for: viewport)
        for (id, loaded) in Array(loadedTiles) {
            if let box = loaded.tile.bounds, box.count == 4,
               (box[2] < bounds.west || box[0] > bounds.east || box[3] < bounds.south || box[1] > bounds.north) {
                removeTile(id)
            }
        }
        status.summary = "表示範囲の3Dデータを読み込み中…"
        status.issue = nil
        status.canRetry = false

        let tiles: [Scene3DTile]
        let title: String
        switch request.mode {
        case .plateau:
            let span = max(viewport.east - viewport.west, viewport.south - viewport.north)
            let lod: RegionalAPI.MeshLOD = span <= 3_000 ? .full : .overview
            tiles = try await Scene3DRemoteMesh.catalog(bbox: bounds).map { .plateau($0, lod) }
            title = "チームAPI USDZ"
        case .baked:
            let slots: [String]
            if let lightingSlots {
                slots = lightingSlots
            } else {
                slots = try await RegionalAPI.lightingSlots().slots_utc
                try Task.checkCancellation()
                lightingSlots = slots
                status.availableSlots = slots
            }
            guard let slot = request.slot ?? slots.first, slots.contains(slot) else {
                throw RegionalAPI.Failure.unsupported("選択した照明は公開スロットにありません")
            }
            tiles = try await Scene3DBakedLighting.catalog(slot: slot, bbox: bounds).map { .baked($0, slot: slot) }
            title = Scene3DSlotFormatter.label(slot)
        }
        try Task.checkCancellation()
        guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }

        let wanted = Set(tiles.map(\.id))
        for id in Array(loadedTiles.keys) where !wanted.contains(id) { removeTile(id) }

        var pending: [Scene3DTile] = []
        var seen: Set<String> = []
        var ready: Set<String> = []
        let focus = frame.coordinate(x: viewport.focusX, z: viewport.focusZ)
        for tile in tiles.sorted(by: { $0.distance(to: focus) < $1.distance(to: focus) }) {
            guard seen.insert(tile.id).inserted else { continue }
            if let key = tile.cacheKey, loadedTiles[tile.id]?.tile.cacheKey == key {
                ready.insert(tile.id)
                continue
            }
            // Keep an already rendered tile visible while its replacement downloads.
            if let key = tile.cacheKey, let node = detachedTiles.object(forKey: key as NSString) {
                detachedTiles.removeObject(forKey: key as NSString)
                attachTile(tile, node: node)
                ready.insert(tile.id)
            } else {
                pending.append(tile)
            }
        }
        let total = wanted.count
        status.summary = "\(title)・\(ready.count)/\(total)タイル"

        var firstError: Error?
        try await withThrowingTaskGroup(of: TileResult.self) { group in
            for tile in pending { enqueue(tile, revision: revision, in: &group) }
            while let item = try await group.next() {
                await Task.yield()
                try Task.checkCancellation()
                guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
                do {
                    let node = try item.result.get().makeNode(frame: frame)
                    try Task.checkCancellation()
                    attachTile(item.tile, node: node)
                    ready.insert(item.tile.id)
                } catch {
                    try Task.checkCancellation()
                    if firstError == nil {
                        firstError = error
                        status.issue = Self.description(error)
                    }
                }
                status.summary = "\(title)・\(ready.count)/\(total)タイル"
            }
        }
        if ready.isEmpty, let firstError { throw firstError }
        status.canRetry = ready.count < total
    }

    private func enqueue(_ tile: Scene3DTile, revision: UUID,
                         in group: inout ThrowingTaskGroup<TileResult, Error>) {
        group.addTask { [budget] in
            do {
                let payload = try await tile.download(budget: budget, revision: revision)
                return TileResult(tile: tile, result: .success(payload))
            } catch {
                return TileResult(tile: tile, result: .failure(error))
            }
        }
    }

    private func attachTile(_ tile: Scene3DTile, node: SCNNode) {
        removeTile(tile.id)
        assets.addChildNode(node)
        loadedTiles[tile.id] = LoadedTile(tile: tile, node: node)
    }

    private func removeTile(_ id: String) {
        guard let loaded = loadedTiles.removeValue(forKey: id) else { return }
        loaded.node.removeFromParentNode()
        if let key = loaded.tile.cacheKey {
            detachedTiles.setObject(loaded.node, forKey: key as NSString, cost: loaded.tile.cacheCost)
        }
    }

    private func discardTiles() {
        for id in Array(loadedTiles.keys) { removeTile(id) }
    }

    func cancelLoad() {
        viewportObserver?.invalidate()
        viewportObserver = nil
        view = nil
        load?.cancel()
        load = nil
    }

    func setRoute(_ route: Scene3DRoute?) {
        guard route != currentRoute else { return }
        currentRoute = route
        routeNode?.removeFromParentNode()
        routeNode = nil
        guard let route else { return }
        let node = Self.routeOverlay(route, frame: frame)
        scene.rootNode.addChildNode(node)
        routeNode = node
    }

    private static func routeOverlay(_ route: Scene3DRoute, frame: Scene3DFrame) -> SCNNode {
        let node = SCNNode()
        let points = route.coordinates.map(frame.placement)
        var vertices: [SCNVector3] = []
        var indices: [UInt32] = []
        for (start, end) in zip(points, points.dropFirst()) {
            let dx = end.x - start.x, dz = end.z - start.z
            let length = hypot(dx, dz)
            guard length > 0.01 else { continue }
            let x = -dz / length * 3.5, z = dx / length * 3.5
            let offset = UInt32(vertices.count)
            vertices.append(contentsOf: [
                SCNVector3(start.x - x, 1.2, start.z - z), SCNVector3(start.x + x, 1.2, start.z + z),
                SCNVector3(end.x + x, 1.2, end.z + z), SCNVector3(end.x - x, 1.2, end.z - z)
            ])
            indices.append(contentsOf: [offset, offset + 1, offset + 2, offset, offset + 2, offset + 3])
        }
        guard !indices.isEmpty else { return node }
        let elements = indices.withUnsafeBytes {
            SCNGeometryElement(data: Data($0), primitiveType: .triangles,
                               primitiveCount: indices.count / 3, bytesPerIndex: MemoryLayout<UInt32>.size)
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)], elements: [elements])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = route.kind == .shade ? Theme.routeBlueUI : Theme.courseRouteUI
        material.isDoubleSided = true
        geometry.materials = [material]
        node.geometry = geometry
        return node
    }

    private static func description(_ error: Error) -> String {
        (error as? RegionalAPI.Failure)?.description ?? error.localizedDescription
    }
}
