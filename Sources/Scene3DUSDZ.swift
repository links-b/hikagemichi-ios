import CoreLocation
import Foundation
import SceneKit
import UIKit

enum Scene3DTile {
    case plateau(RegionalAPI.PlateauCatalog.Tile, RegionalAPI.MeshLOD)
    case baked(RegionalAPI.LightingCatalog.Tile, slot: String)

    var id: String {
        switch self {
        case let .plateau(tile, _): return tile.id
        case let .baked(tile, _): return tile.tile
        }
    }

    var bounds: [Double]? {
        switch self {
        case let .plateau(tile, _): return tile.bounds
        case let .baked(tile, _): return tile.bounds
        }
    }

    var cacheKey: String? {
        switch self {
        case let .plateau(tile, lod):
            guard let etag = tile.lods?[lod.rawValue]?.etag else { return nil }
            return "plateau:\(tile.id):\(lod.rawValue):\(etag)"
        case let .baked(tile, slot):
            guard let atlas = tile.atlas,
                  let building = tile.surfaces?.building?.textures?["png"]?.revision,
                  let ground = tile.surfaces?.ground?.textures?["png"]?.revision else { return nil }
            let buildingMesh = tile.surfaces?.building?.mesh?.etag ?? ""
            let groundMesh = tile.surfaces?.ground?.mesh?.etag ?? ""
            return "baked:\(slot):\(tile.tile):\(atlas):\(buildingMesh):\(groundMesh):\(building):\(ground)"
        }
    }

    var cacheCost: Int {
        switch self {
        case let .plateau(tile, lod):
            return max(tile.lods?[lod.rawValue]?.decoded_bytes ?? 0, 1_048_576)
        case let .baked(tile, _):
            return [tile.surfaces?.building, tile.surfaces?.ground].reduce(0) { cost, surface in
                guard let texture = surface?.textures?["png"], let width = texture.width, let height = texture.height,
                      (1...8192).contains(width), (1...8192).contains(height) else { return cost + 8_388_608 }
                return cost + (width * height * 4) + 1_048_576
            }
        }
    }

    func distance(to focus: CLLocationCoordinate2D) -> Double {
        guard let bounds, bounds.count == 4 else { return .infinity }
        let longitude = focus.longitude, latitude = focus.latitude
        let dx = (bounds[0] + bounds[2]) / 2 - longitude, dy = (bounds[1] + bounds[3]) / 2 - latitude
        return hypot(dx * cos(latitude * .pi / 180), dy)
    }

    func download(budget: RegionalAssetBudget, revision: UUID) async throws -> Scene3DTilePayload {
        switch self {
        case let .plateau(tile, lod):
            return try await Scene3DRemoteMesh.download(tile, lod: lod, budget: budget, revision: revision)
        case let .baked(tile, slot):
            return try await Scene3DBakedLighting.download(tile, slot: slot, budget: budget, revision: revision)
        }
    }
}

struct Scene3DTilePayload: Sendable {
    struct Surface: Sendable {
        let mesh: Data
        var texture: Data? = nil
    }

    let name: String
    let east: Double
    let south: Double
    let surfaces: [Surface]

    // SceneKit imports and scene graph mutations must stay on the same actor.
    @MainActor
    func makeNode(frame: Scene3DFrame) throws -> SCNNode {
        let node = SCNNode()
        node.name = name
        node.position = frame.placement(east: east, south: south)
        for surface in surfaces {
            try Task.checkCancellation()
            let model = try Self.decode(surface.mesh)
            if let texture = surface.texture {
                try Self.applyTexture(texture, to: model)
            } else {
                model.enumerateChildNodes { child, _ in
                    child.castsShadow = false
                    for material in child.geometry?.materials ?? [] {
                        material.lightingModel = .constant
                    }
                }
            }
            node.addChildNode(model)
        }
        return node
    }

    @MainActor
    private static func applyTexture(_ data: Data, to model: SCNNode) throws {
        guard let image = UIImage(data: data) else {
            throw RegionalAPI.Failure.malformed("照明テクスチャを PNG として読めません")
        }
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        // USD の st と PNG の向きは API 側で揃っている。
        var textured = false
        model.enumerateChildNodes { child, _ in
            child.castsShadow = false
            guard let geometry = child.geometry, !geometry.sources(for: .texcoord).isEmpty else { return }
            geometry.materials = [material]
            textured = true
        }
        guard textured else {
            throw RegionalAPI.Failure.malformed("照明 USDZ にテクスチャ座標がありません")
        }
    }

    @MainActor
    private static func decode(_ data: Data) throws -> SCNNode {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("Tile.usdz")
        try data.write(to: url)
        let root = try SCNScene(url: url, options: nil).rootNode.clone()
        var hasGeometry = false
        root.enumerateChildNodes { node, stop in
            if node.geometry != nil {
                hasGeometry = true
                stop.pointee = true
            }
        }
        guard hasGeometry else {
            throw RegionalAPI.Failure.malformed("USDZ に描画できるメッシュがありません")
        }
        return root
    }
}

/// PLATEAU の地物と素材を含む USDZ を取得する。
enum Scene3DRemoteMesh {
    static func catalog(bbox: RegionalAPI.BBox) async throws -> [RegionalAPI.PlateauCatalog.Tile] {
        let catalog = try await RegionalAPI.plateauTiles(bbox: bbox)
        guard catalog.mesh_format?.lowercased() == "usdz", catalog.unit == "m",
              catalog.axis_order == ["east", "up", "south"],
              catalog.world_crs == "tokyo-local-mercator-v1", catalog.world_origin == TokyoMapProjection.worldOrigin else {
            throw RegionalAPI.Failure.malformed("PLATEAU USDZ の座標系が一致しません")
        }
        guard !catalog.tiles.isEmpty else {
            throw RegionalAPI.Failure.unsupported("この範囲に PLATEAU タイルがありません")
        }

        return catalog.tiles
    }

    static func download(_ tile: RegionalAPI.PlateauCatalog.Tile, lod: RegionalAPI.MeshLOD,
                         budget: RegionalAssetBudget, revision: UUID) async throws -> Scene3DTilePayload {
        guard let origin = tile.origin_world_m, origin.count == 2, origin.allSatisfy(\.isFinite) else {
            throw RegionalAPI.Failure.malformed("タイル \(tile.id) の配置座標がありません")
        }
        let data = try await budget.fetch(revision: revision) {
            try await RegionalAPI.plateauMesh(tile: tile.id, lod: lod, expectedETag: tile.lods?[lod.rawValue]?.etag)
        }
        return Scene3DTilePayload(name: tile.id, east: origin[0], south: origin[1], surfaces: [.init(mesh: data)])
    }
}

enum Scene3DBakedLighting {
    static func catalog(slot: String, bbox: RegionalAPI.BBox) async throws -> [RegionalAPI.LightingCatalog.Tile] {
        let catalog = try await RegionalAPI.lightingTiles(slot: slot, bbox: bbox)
        guard catalog.slot == slot, catalog.mesh_format?.lowercased() == "usdz",
              catalog.texcoord?.text == "st", catalog.texcoord_origin == "bottom-left" else {
            throw RegionalAPI.Failure.malformed("照明 USDZ のスロットまたはテクスチャ座標が一致しません")
        }
        let tiles = catalog.tiles
        guard !tiles.isEmpty else {
            throw RegionalAPI.Failure.unsupported("この範囲にベイク済み照明はありません")
        }
        return tiles
    }

    static func download(_ tile: RegionalAPI.LightingCatalog.Tile, slot: String,
                         budget: RegionalAssetBudget, revision: UUID) async throws -> Scene3DTilePayload {
        guard let atlas = tile.atlas, let origin = tile.origin_world_m, origin.count == 2,
              origin.allSatisfy(\.isFinite), tile.world_crs == "tokyo-local-mercator-v1",
              tile.axes == ["east", "up", "south"] else {
            throw RegionalAPI.Failure.malformed("照明タイル \(tile.tile) の配置情報が不正です")
        }
        guard let surfaces = tile.surfaces,
              let building = surfaces.building, building.mesh != nil, let buildingPNG = building.textures?["png"],
              let ground = surfaces.ground, ground.mesh != nil, let groundPNG = ground.textures?["png"] else {
            throw RegionalAPI.Failure.malformed("照明タイル \(tile.tile) のメッシュまたはテクスチャがありません")
        }

        var downloaded: [Scene3DTilePayload.Surface] = []
        for (surface, png, meshTag) in [(RegionalAPI.LightingSurface.building, buildingPNG, building.mesh?.etag),
                                       (.ground, groundPNG, ground.mesh?.etag)] {
            try Task.checkCancellation()
            async let pendingMesh = budget.fetch(revision: revision) {
                try await RegionalAPI.lightingMesh(tile: tile.tile, surface: surface,
                                                   atlas: atlas, expectedETag: meshTag)
            }
            async let pendingTexture = budget.fetch(revision: revision) {
                try await RegionalAPI.lightingTexture(slot: slot, tile: tile.tile, surface: surface,
                                                       format: .png, revision: png.revision, expectedETag: png.etag)
            }
            let (mesh, texture) = try await (pendingMesh, pendingTexture)
            guard texture.atlas == atlas else {
                throw RegionalAPI.Failure.malformed("照明テクスチャの atlas が目録と一致しません")
            }
            downloaded.append(.init(mesh: mesh, texture: texture.bytes))
        }
        return Scene3DTilePayload(name: tile.tile, east: origin[0], south: origin[1], surfaces: downloaded)
    }
}
