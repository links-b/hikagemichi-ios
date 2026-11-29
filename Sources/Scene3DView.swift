import SwiftUI
import SceneKit
import CoreLocation

/// 経路 API の LineString を、その形を保ったまま 3D に重ねる。
struct Scene3DRoute: Equatable {
    let coordinates: [CLLocationCoordinate2D]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.coordinates.elementsEqual(rhs.coordinates) {
            $0.latitude == $1.latitude && $0.longitude == $1.longitude
        }
    }

    static func from(course: Course?, route: RouteComparison?) -> Self? {
        let coordinates = route != nil ? route?.shade?.coordinates : course?.coordinates
        guard let coordinates, coordinates.count >= 2 else { return nil }
        return Self(coordinates: coordinates)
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
    private var activeRequest: Scene3DRequest?
    private var load: Task<Void, Never>?
    private var routeNode: SCNNode?
    private var currentRoute: Scene3DRoute?

    init(center: CLLocationCoordinate2D, radiusMeters: Double, status: Scene3DStatus) {
        frame = Scene3DFrame(center: center)
        self.radiusMeters = radiusMeters
        self.status = status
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
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.defaultCameraController.target = SCNVector3Zero
        view.defaultCameraController.minimumVerticalAngle = 5
        view.defaultCameraController.maximumVerticalAngle = 80
        view.cameraControlConfiguration.allowsTranslation = false
        view.cameraControlConfiguration.autoSwitchToFreeCamera = false
        view.antialiasingMode = .multisampling2X
    }

    func setRequest(_ request: Scene3DRequest) {
        guard activeRequest != request else { return }
        activeRequest = request
        cancelLoad()
        assets.childNodes.forEach { $0.removeFromParentNode() }

        load = Task { [weak self, frame, radiusMeters] in
            guard let self, !Task.isCancelled else { return }
            self.status.summary = "チームAPIから3Dデータを読み込み中…"
            self.status.issue = nil
            self.status.canRetry = false
            do {
                let bounds = frame.bounds(radiusMeters: radiusMeters)
                switch request.mode {
                case .plateau:
                    let result = try await Scene3DRemoteMesh.load(bbox: bounds, frame: frame)
                    try Task.checkCancellation()
                    self.assets.addChildNode(result.node)
                    self.status.summary = "チームAPI USDZ・\(result.tiles)タイル"
                case .baked:
                    try await self.loadBakedLighting(slot: request.slot, bounds: bounds)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.status.summary = "チームAPIの3Dデータを表示できません"
                self.status.issue = Self.description(error)
                self.status.canRetry = true
            }
        }
    }

    private func loadBakedLighting(slot requested: String?, bounds: RegionalAPI.BBox) async throws {
        let slots = try await RegionalAPI.lightingSlots().slots_utc
        try Task.checkCancellation()
        status.availableSlots = slots
        guard let slot = requested ?? slots.first, slots.contains(slot) else {
            throw RegionalAPI.Failure.unsupported("選択した照明は公開スロットにありません")
        }

        let tiles = try await Scene3DBakedLighting.catalog(slot: slot, bbox: bounds)
        try Task.checkCancellation()
        let time = Scene3DSlotFormatter.label(slot)
        var loaded = 0
        var firstError: Error?
        status.summary = "\(time)・0/\(tiles.count)タイル"

        for (index, tile) in tiles.enumerated() {
            if index > 0 { try await Task.sleep(for: Scene3DBakedLighting.tileRefillInterval) }
            do {
                let node = try await Scene3DBakedLighting.load(tile, slot: slot, frame: frame)
                try Task.checkCancellation()
                assets.addChildNode(node)
                loaded += 1
            } catch {
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
            }
            status.summary = "\(time)・\(loaded)/\(tiles.count)タイル"
            if let firstError { status.issue = Self.description(firstError) }
        }

        if loaded == 0, let firstError { throw firstError }
        status.canRetry = loaded < tiles.count
    }

    func cancelLoad() {
        load?.cancel()
        load = nil
    }

    func setRoute(_ route: Scene3DRoute?) {
        guard route != currentRoute else { return }
        currentRoute = route
        routeNode?.removeFromParentNode()
        routeNode = nil
        guard let route else { return }
        let node = Self.routeOverlay(route.coordinates, frame: frame)
        scene.rootNode.addChildNode(node)
        routeNode = node
    }

    private static func routeOverlay(_ coordinates: [CLLocationCoordinate2D], frame: Scene3DFrame) -> SCNNode {
        let node = SCNNode()
        let points = coordinates.map(frame.placement)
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
        material.diffuse.contents = Theme.routeBlueUI
        material.isDoubleSided = true
        geometry.materials = [material]
        node.geometry = geometry
        return node
    }

    private static func description(_ error: Error) -> String {
        (error as? RegionalAPI.Failure)?.description ?? error.localizedDescription
    }
}
