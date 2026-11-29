import Foundation
import SceneKit
import UIKit

enum Scene3DSource {
    case bundledPlateau(buildings: Int)
    case regionalUSDZ(tiles: Int)

    var label: String {
        switch self {
        case .bundledPlateau(let count): return "端末の PLATEAU・\(count)棟"
        case .regionalUSDZ(let count): return "チームAPI USDZ・\(count)タイル"
        }
    }
}

/// PLATEAU の地物と素材を含む USDZ のシーン階層を読み込む。
enum Scene3DRemoteMesh {
    static func load(bbox: RegionalAPI.BBox, frame: Scene3DFrame) async throws -> (node: SCNNode, tiles: Int) {
        let catalog = try await RegionalAPI.plateauTiles(bbox: bbox)
        guard catalog.mesh_format?.lowercased() == "usdz", catalog.unit == "m",
              catalog.axis_order == ["east", "up", "south"],
              catalog.world_crs == "tokyo-local-mercator-v1", catalog.world_origin == Scene3DFrame.worldOrigin else {
            throw RegionalAPI.Failure.malformed("PLATEAU USDZ の座標系が一致しません")
        }
        guard !catalog.tiles.isEmpty else {
            throw RegionalAPI.Failure.unsupported("この範囲に PLATEAU タイルがありません")
        }

        let root = SCNNode()
        root.name = "PLATEAU USDZ"
        // タイルの取得を順に行い、範囲内のすべてを読めてからシーンを切り替える。
        for tile in catalog.tiles {
            try Task.checkCancellation()
            guard let origin = tile.origin_world_m, origin.count == 2, origin.allSatisfy(\.isFinite) else {
                throw RegionalAPI.Failure.malformed("タイル \(tile.id) の配置座標がありません")
            }
            let data = try await RegionalAPI.plateauMesh(tile: tile.id)
            try Task.checkCancellation()
            let node = SCNNode()
            node.name = tile.id
            node.position = frame.placement(east: origin[0], south: origin[1])
            node.addChildNode(try decode(data))
            root.addChildNode(node)
        }
        return (root, catalog.tiles.count)
    }

    fileprivate static func decode(_ data: Data) throws -> SCNNode {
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

enum Scene3DBakedLighting {
    // 1タイルで4アセット × 8クレジット。証明書ごとの補充は毎秒2クレジット。
    static let tileRefillInterval: Duration = .seconds(16)

    static func catalog(bbox: RegionalAPI.BBox) async throws -> (slot: String, tiles: [RegionalAPI.LightingCatalog.Tile]) {
        guard let slot = try await RegionalAPI.lightingSlots().slots_utc.first else {
            throw RegionalAPI.Failure.unsupported("ベイク済み照明のスロットがありません")
        }
        let catalog = try await RegionalAPI.lightingTiles(slot: slot, bbox: bbox)
        guard catalog.mesh_format?.lowercased() == "usdz", catalog.texcoord?.text == "st",
              catalog.texcoord_origin == "bottom-left" else {
            throw RegionalAPI.Failure.malformed("照明 USDZ のテクスチャ座標が一致しません")
        }
        let tiles = catalog.tiles.filter {
            $0.surfaces?.building?.mesh != nil && $0.surfaces?.building?.textures?["png"] != nil &&
            $0.surfaces?.ground?.mesh != nil && $0.surfaces?.ground?.textures?["png"] != nil
        }
        guard !tiles.isEmpty else {
            throw RegionalAPI.Failure.unsupported("この範囲にベイク済み照明はありません")
        }
        let longitude = (bbox.west + bbox.east) / 2
        let latitude = (bbox.south + bbox.north) / 2
        func distance(_ tile: RegionalAPI.LightingCatalog.Tile) -> Double {
            guard let bounds = tile.bounds, bounds.count == 4 else { return .infinity }
            return hypot((bounds[0] + bounds[2]) / 2 - longitude, (bounds[1] + bounds[3]) / 2 - latitude)
        }
        return (slot, tiles.sorted { distance($0) < distance($1) })
    }

    static func load(_ tile: RegionalAPI.LightingCatalog.Tile, slot: String, frame: Scene3DFrame) async throws -> SCNNode {
        guard let atlas = tile.atlas, let origin = tile.origin_world_m, origin.count == 2,
              origin.allSatisfy(\.isFinite), tile.world_crs == "tokyo-local-mercator-v1",
              tile.axes == ["east", "up", "south"] else {
            throw RegionalAPI.Failure.malformed("照明タイル \(tile.tile) の配置情報が不正です")
        }

        let node = SCNNode()
        node.name = tile.tile
        node.position = frame.placement(east: origin[0], south: origin[1])
        for (surface, entry) in [(RegionalAPI.LightingSurface.building, tile.surfaces?.building),
                                 (.ground, tile.surfaces?.ground)] {
            try Task.checkCancellation()
            let mesh = try await RegionalAPI.lightingMesh(tile: tile.tile, surface: surface, atlas: atlas)
            let texture = try await RegionalAPI.lightingTexture(slot: slot, tile: tile.tile, surface: surface,
                                                                format: .png, revision: entry?.textures?["png"]?.revision)
            guard texture.atlas == atlas else {
                throw RegionalAPI.Failure.malformed("照明テクスチャの atlas が目録と一致しません")
            }
            let model = try Scene3DRemoteMesh.decode(mesh)
            guard let image = UIImage(data: texture.bytes) else {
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
            node.addChildNode(model)
        }
        return node
    }
}
