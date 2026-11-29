import Foundation
import MapKit
import Metal
import SceneKit

/// Orthographic roof coverage rendered from the same AWS building USDZ used in 3D.
final class RegionalBuildingRoof: NSObject, MKOverlay {
    struct Key: Hashable {
        let tile: String
        let atlas: String
        let etag: String?
        let pixels: Int
    }

    struct Source {
        let key: Key
        let rect: MKMapRect
        let east: Double
        let south: Double

        init?(tile: RegionalAPI.LightingCatalog.Tile, viewport: RegionalGroundTexture.Viewport) {
            guard let building = tile.surfaces?.building, let mesh = building.mesh,
                  let atlas = tile.atlas, let rect = viewport.mapRect(from: building.bounds),
                  let origin = tile.origin_world_m, origin.count == 2, origin.allSatisfy(\.isFinite),
                  tile.world_crs == "tokyo-local-mercator-v1", tile.axes == ["east", "up", "south"] else { return nil }
            key = Key(tile: tile.tile, atlas: atlas, etag: mesh.etag, pixels: viewport.pixels(for: rect))
            self.rect = rect
            east = origin[0]
            south = origin[1]
        }
    }

    let key: Key
    let boundingMapRect: MKMapRect
    let mask: CGImage

    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    private init(source: Source, mask: CGImage) {
        key = source.key
        boundingMapRect = source.rect
        self.mask = mask
    }

    static func load(_ source: Source, revision: UUID) async throws -> RegionalBuildingRoof {
        let key = source.key
        let data = try await RegionalAssetBudget.shared.fetch(revision: revision) {
            try await RegionalAPI.lightingMesh(tile: key.tile, surface: .building,
                                               atlas: key.atlas, expectedETag: key.etag)
        }
        let payload = Scene3DTilePayload(name: key.tile, east: source.east, south: source.south,
                                        surfaces: [.init(mesh: data)])
        return try await render(source, payload: payload)
    }

    @MainActor
    private static func render(_ source: Source,
                               payload: Scene3DTilePayload) throws -> RegionalBuildingRoof {
        try Task.checkCancellation()
        guard let renderer else {
            throw RegionalAPI.Failure.unsupported("建物モデルを描画できません")
        }

        let rect = source.rect
        let northwest = TokyoMapProjection.project(MKMapPoint(x: rect.minX, y: rect.minY).coordinate)
        let southeast = TokyoMapProjection.project(MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate)
        let center = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        let width = southeast.east - northwest.east
        let height = southeast.south - northwest.south
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw RegionalAPI.Failure.malformed("建物モデルの範囲が不正です")
        }
        let pixels = Double(source.key.pixels)
        let size = CGSize(width: max(1, (pixels * width / max(width, height)).rounded()),
                          height: max(1, (pixels * height / max(width, height)).rounded()))

        let scene = SCNScene()
        scene.background.contents = UIColor.black
        let building = try payload.makeNode(frame: Scene3DFrame(center: center))
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor.white
        material.isDoubleSided = true
        building.enumerateChildNodes { child, _ in child.geometry?.materials = [material] }
        scene.rootNode.addChildNode(building)

        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = max(height, width * size.height / size.width)
        camera.zNear = 1
        camera.zFar = 2_000
        var projection = camera.projectionTransform(withViewportSize: size)
        projection.m11 = Float(2 / width)
        projection.m22 = Float(2 / height)
        // Custom projections passed to the Metal renderer need a depth range of 0...1.
        let depth = camera.zFar - camera.zNear
        projection.m33 = Float(-1 / depth)
        projection.m43 = Float(-camera.zNear / depth)
        camera.projectionTransform = projection
        let overhead = SCNNode()
        overhead.camera = camera
        overhead.position = SCNVector3(0, 1_000, 0)
        overhead.eulerAngles.x = -.pi / 2
        scene.rootNode.addChildNode(overhead)

        renderer.scene = scene
        renderer.pointOfView = overhead
        defer {
            renderer.pointOfView = nil
            renderer.scene = nil
        }
        guard let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .none).cgImage,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw RegionalAPI.Failure.unsupported("屋根レイヤーを描画できません")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else {
            throw RegionalAPI.Failure.unsupported("屋根レイヤーの画素を読み取れません")
        }
        let coverage = UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * context.height)
        guard coverage.contains(where: { $0 > 0 }), let mask = context.makeImage() else {
            throw RegionalAPI.Failure.malformed("屋根レイヤーに描画された建物がありません")
        }
        return RegionalBuildingRoof(source: source, mask: mask)
    }

    @MainActor
    private static let renderer = MTLCreateSystemDefaultDevice().map { SCNRenderer(device: $0, options: nil) }
}

final class RegionalBuildingRoofRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let tile = overlay as? RegionalBuildingRoof else { return }
        let bounds = rect(for: tile.boundingMapRect)
        context.saveGState()
        context.clip(to: rect(for: mapRect))
        context.translateBy(x: 0, y: bounds.minY + bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: bounds, mask: tile.mask)
        context.setFillColor(UIColor(red: 0.93, green: 0.91, blue: 0.88, alpha: 1).cgColor)
        context.fill(bounds)
        context.restoreGState()
    }
}
