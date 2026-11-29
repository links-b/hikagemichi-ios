import Foundation
import SceneKit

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
