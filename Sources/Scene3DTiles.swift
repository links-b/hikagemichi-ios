import Foundation
import SceneKit
import CoreLocation

/// **チームAPI（Regional API）の PLATEAU タイルを 3D シーンに置く層。**
///
/// 配信形式は 2026-11-29 に GLB → **USDZ** になった（`/v1/plateau/tiles` の
/// `mesh_format: "USDZ"`、`lods.*.path` に `&format=usdz`）。USDZ は iOS ネイティブなので
/// `SCNScene(url:)` に**そのまま**渡せる（変換も外部ライブラリも要らない）。
///
/// ## 実測（2026-11-29・Mac の SceneKit で先に確かめた）
/// - `overview` 1枚 = 配線 64〜108KB / 展開 144〜239KB、三角 8,600〜16,000
/// - `SCNScene(url:)` の読み込みは **1枚 430〜710ms**（これが一番重い）
/// - タイル 53393589 の bbox は `x 12…1157 / y 0…150 / z -5…950`
///   ＝ **+X 東・+Y 上・+Z 南のまま**で、SceneKit は軸を勝手に回さない。
///   だから `Scene3DFrame` と同じ向きで、位置だけ合わせれば乗る。
///
/// ## 罠
/// - **`flattenedClone()` は使えない。** USD の中身は実際に描かれるまで作られないので、
///   読み込み直後に畳むと**三角形0個の空ノード**になる（実測：1,374ノード→畳むと tris=0）。
///   `SCNShape` で踏んだのと同じ罠（`Scene3DGeometry` の解説）。ノード木のまま置く。
/// - 1枚あたりノードが約1,400個ある（建物＋地物）。**枚数を増やすと描画の呼び出しが増える**
///   ので、既定は中心に近い4枚まで。
/// - WAF は 60秒・同一IPあたり約100リクエスト。**同時2本**・`overview` 固定・近い順に数枚だけ。
///   429 が来たらその時点でやめる（`Retry-After` の再試行は `RegionalAPI.getRaw` が1回だけ）。
enum Scene3DTiles {

    /// 近い順に何枚まで置くか（1枚 ≒ 1.15km × 0.95km なので、半径800m なら4枚で足りる）
    static let maxTiles = 4
    /// 同時リクエスト数（WAF のため絶対に増やさない）
    static let concurrency = 2

    struct Placed {
        let tile: String
        let node: SCNNode
        /// その SCNNode 以下の三角形の実数
        let triangles: Int
        let nodes: Int
        let buildings: Int
        let bytes: Int
        let fetchMs: Double
        let parseMs: Double
    }

    struct Result {
        var placed: [Placed] = []
        var catalogTiles = 0
        var catalogMs = 0.0
        var totalMs = 0.0
        var dataset: String?
        var attribution: String?
        var format = "USDZ"
        var failures: [String] = []

        var triangles: Int { placed.reduce(0) { $0 + $1.triangles } }
        var buildings: Int { placed.reduce(0) { $0 + $1.buildings } }
        var bytes: Int { placed.reduce(0) { $0 + $1.bytes } }
        var nodeCount: Int { placed.reduce(0) { $0 + $1.nodes } }
    }

    // MARK: - 入口

    /// 画面中心の周りのタイルを落として、`Scene3DFrame` に合わせて置いたノードを返す。
    /// 1枚も置けなければ `nil`（＝呼ぶ側は同梱 PLATEAU の押し出しのままにする）。
    static func load(center: CLLocationCoordinate2D, radiusMeters: Double,
                     frame: Scene3DFrame) async -> Result? {
        if let dir = localDirectoryArgument() {
            return await loadLocal(dir: dir, center: center, radiusMeters: radiusMeters, frame: frame)
        }
        // 落ちる側（同梱の押し出し）を確かめるための裏口
        if ProcessInfo.processInfo.arguments.contains("-notiles") {
            Perf.log("Scene3DTiles: -notiles が付いているので API のタイルは使わない")
            return nil
        }
        guard RegionalAPI.isEnrolled else {
            Perf.log("Scene3DTiles: クライアント証明書が無いので API のタイルは使わない")
            return nil
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        var result = Result()

        let dLat = radiusMeters / 111_320.0
        let dLon = radiusMeters / (111_320.0 * cos(center.latitude * .pi / 180))
        let bbox = RegionalAPI.BBox(west: center.longitude - dLon, south: center.latitude - dLat,
                                    east: center.longitude + dLon, north: center.latitude + dLat)
        let catalog: RegionalAPI.PlateauCatalog
        let tc = CFAbsoluteTimeGetCurrent()
        do { catalog = try await RegionalAPI.plateauTiles(bbox: bbox) }
        catch {
            let f = (error as? RegionalAPI.Failure) ?? RegionalAPI.classify(error)
            Perf.log("Scene3DTiles: 目録が取れません × \(f.description)")
            return nil
        }
        result.catalogMs = (CFAbsoluteTimeGetCurrent() - tc) * 1000
        result.catalogTiles = catalog.tiles.count
        result.dataset = catalog.dataset
        result.attribution = catalog.attribution
        result.format = catalog.mesh_format ?? "USDZ"
        guard !catalog.tiles.isEmpty else {
            Perf.log("Scene3DTiles: この範囲にタイルが無い（tiles が空）")
            return nil
        }

        let wanted = nearest(catalog.tiles, to: center, limit: maxTiles)
        Perf.log(String(format: "Scene3DTiles: 目録 %d枚 %.0fms → 近い %d枚を取る（%@）",
                        catalog.tiles.count, result.catalogMs, wanted.count, result.format))

        // 同時 2 本。1本が 429 で落ちたら残りは取らない（WAF を怒らせない）
        var stop = false
        var queue = wanted
        await withTaskGroup(of: (RegionalAPI.PlateauCatalog.Tile, Swift.Result<(Data, Double), Error>).self) { group in
            func push() {
                guard !stop, let t = queue.first else { return }
                queue.removeFirst()
                group.addTask {
                    let t1 = CFAbsoluteTimeGetCurrent()
                    // 同じ版（etag）が手元にあれば叩かない。WAF は 60秒で約100リクエストなので、
                    // 画面を往復するたびに5本ずつ増やさない
                    if let cached = cachedBytes(for: t) { return (t, .success((cached, 0))) }
                    do {
                        let mesh = try await RegionalAPI.plateauMesh(tile: t.id, lod: .overview)
                        return (t, .success((mesh.bytes, (CFAbsoluteTimeGetCurrent() - t1) * 1000)))
                    } catch { return (t, .failure(error)) }
                }
            }
            for _ in 0..<concurrency { push() }
            while let (tile, outcome) = await group.next() {
                switch outcome {
                case .success(let (data, ms)):
                    if let p = place(tile: tile, data: data, fetchMs: ms, frame: frame) {
                        result.placed.append(p)
                    } else {
                        result.failures.append("\(tile.id): SceneKit が読めません")
                    }
                case .failure(let error):
                    let f = (error as? RegionalAPI.Failure) ?? RegionalAPI.classify(error)
                    result.failures.append("\(tile.id): \(f.description)")
                    if f.status == 429 {
                        stop = true
                        Perf.log("Scene3DTiles: 429 が出たので残りは取らない")
                    }
                }
                push()
            }
        }

        result.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        guard !result.placed.isEmpty else {
            Perf.log("Scene3DTiles: 1枚も置けなかった（\(result.failures.joined(separator: " / "))）")
            return nil
        }
        Perf.log(String(format: "Scene3DTiles: %d枚 置いた 三角%d ノード%d %dKB 計%.0fms（%@）",
                        result.placed.count, result.triangles, result.nodeCount,
                        result.bytes / 1024, result.totalMs,
                        result.placed.map { String(format: "%@ 取得%.0fms 読込%.0fms", $0.tile, $0.fetchMs, $0.parseMs) }
                            .joined(separator: " / ")))
        if !result.failures.isEmpty { Perf.log("Scene3DTiles: 取れなかった分 \(result.failures.joined(separator: " / "))") }
        return result
    }

    // MARK: - 取ってきた物の置き場所（etag ごと）

    /// 落とした USDZ の置き場所。**版（etag）をファイル名に入れる**ので、
    /// 向こうがメッシュを焼き直したら別のファイルになり、古い絵が残らない。
    static func cacheURL(for tile: RegionalAPI.PlateauCatalog.Tile, lod: String = "overview") -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-usdz", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tag = (tile.lods?[lod]?.etag ?? "x").prefix(12)
        return dir.appendingPathComponent("\(tile.id)-\(lod)-\(tag).usdz")
    }

    private static func cachedBytes(for tile: RegionalAPI.PlateauCatalog.Tile) -> Data? {
        let u = cacheURL(for: tile)
        guard let d = try? Data(contentsOf: u), !d.isEmpty else { return nil }
        // 目録の `decoded_bytes` と食い違う＝途中で切れた物なので捨てる
        if let want = tile.lods?["overview"]?.decoded_bytes, want > 0, d.count != want {
            try? FileManager.default.removeItem(at: u)
            return nil
        }
        return d
    }

    // MARK: - 置く

    /// タイルの中心が画面中心に近い順。
    private static func nearest(_ tiles: [RegionalAPI.PlateauCatalog.Tile],
                                to center: CLLocationCoordinate2D, limit: Int)
        -> [RegionalAPI.PlateauCatalog.Tile] {
        func d(_ t: RegionalAPI.PlateauCatalog.Tile) -> Double {
            guard let b = t.bounds, b.count >= 4 else { return .greatestFiniteMagnitude }
            let lon = (b[0] + b[2]) / 2, lat = (b[1] + b[3]) / 2
            let dx = (lon - center.longitude) * 111_320 * cos(center.latitude * .pi / 180)
            let dy = (lat - center.latitude) * 111_320
            return dx * dx + dy * dy
        }
        return tiles.sorted { d($0) < d($1) }.prefix(limit).map { $0 }
    }

    /// USDZ のバイト列を一時ファイルに書いて `SCNScene(url:)` で読み、
    /// タイルのアンカーの位置に置いたノードを返す。
    ///
    /// 座標合わせ: タイルの `origin`（WGS84 の `[経度, 緯度]`）は `origin_world_m`
    /// （東京ローカル平面の `[east, south]`）と**同じ点**なので、`Scene3DFrame` で
    /// 緯度経度から x/z に直すのが一番素直（API の world 平面の式を書き写さなくて済む）。
    /// USDZ の頂点はそのアンカーからの相対メートル（`x = origin_world_m[0] + vx`）。
    /// `origin` が無い目録に当たった時だけ `origin_world_m` を逆算する。
    private static func place(tile: RegionalAPI.PlateauCatalog.Tile, data: Data,
                              fetchMs: Double, frame: Scene3DFrame) -> Placed? {
        let t0 = CFAbsoluteTimeGetCurrent()
        // **拡張子は必須**。SceneKit は拡張子で読み方を決めるので `.usdz` でないと読めない
        let url = cacheURL(for: tile)
        do { try data.write(to: url, options: .atomic) } catch {
            Perf.log("Scene3DTiles: \(tile.id) を書けません \(error.localizedDescription)")
            return nil
        }
        guard let node = loadNode(url: url) else { return nil }
        let parseMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000

        guard let anchor = anchorCoordinate(tile) else {
            Perf.log("Scene3DTiles: \(tile.id) に origin が無い")
            return nil
        }
        let (x, z) = frame.xz(anchor)
        node.position = SCNVector3(x, 0, z)
        node.name = "plateau-usdz-\(tile.id)"
        var tris = 0, nodes = 0
        walk(node) { n in
            nodes += 1
            tris += n.geometry?.elements.reduce(0) { $0 + $1.primitiveCount } ?? 0
            n.castsShadow = true
        }
        return Placed(tile: tile.id, node: node, triangles: tris, nodes: nodes,
                      buildings: tile.buildings ?? 0, bytes: data.count,
                      fetchMs: fetchMs, parseMs: parseMs)
    }

    private static func loadNode(url: URL) -> SCNNode? {
        guard let scene = try? SCNScene(url: url, options: nil) else { return nil }
        let container = SCNNode()
        // **`flattenedClone()` にしない**（USD は遅延で、畳むと中身が消える。上の注を参照）
        for child in scene.rootNode.childNodes { container.addChildNode(child) }
        return container.childNodes.isEmpty ? nil : container
    }

    private static func walk(_ n: SCNNode, _ body: (SCNNode) -> Void) {
        body(n)
        for c in n.childNodes { walk(c, body) }
    }

    /// `origin`（WGS84）があればそれ。無ければ `origin_world_m` から東京ローカル平面
    /// （`R = a·cos φ₀`・原点 139.76713, 35.68124・メートル）を逆に解く。
    static func anchorCoordinate(_ tile: RegionalAPI.PlateauCatalog.Tile) -> CLLocationCoordinate2D? {
        if let o = tile.origin, o.count >= 2 {
            return CLLocationCoordinate2D(latitude: o[1], longitude: o[0])
        }
        guard let w = tile.origin_world_m, w.count >= 2 else { return nil }
        let a = 6_378_137.0
        let lon0 = 139.76713 * .pi / 180, lat0 = 35.68124 * .pi / 180
        let R = a * cos(lat0)
        let lam = lon0 + w[0] / R
        let y = asinh(tan(lat0)) - w[1] / R
        let phi = atan(sinh(y))
        return CLLocationCoordinate2D(latitude: phi * 180 / .pi, longitude: lam * 180 / .pi)
    }

    // MARK: - 手元のファイルから読む（`-usdzlocal <dir>`）

    /// 証明書・回線が無い所で**置き場所と向きだけ**を確かめるための裏口。
    /// `<dir>/catalog.json`（`/v1/plateau/tiles` の素の応答）と `<dir>/<タイルID>.usdz` を読む。
    /// 通信はしない。本番の経路とは別。
    private static func localDirectoryArgument() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-usdzlocal"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func loadLocal(dir: String, center: CLLocationCoordinate2D,
                                  radiusMeters: Double, frame: Scene3DFrame) async -> Result? {
        let t0 = CFAbsoluteTimeGetCurrent()
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        guard let json = try? Data(contentsOf: base.appendingPathComponent("catalog.json")),
              let catalog = try? JSONDecoder().decode(RegionalAPI.PlateauCatalog.self, from: json) else {
            Perf.log("Scene3DTiles: \(dir)/catalog.json が読めません")
            return nil
        }
        var result = Result()
        result.catalogTiles = catalog.tiles.count
        result.dataset = catalog.dataset
        result.attribution = catalog.attribution
        result.format = (catalog.mesh_format ?? "USDZ") + "（手元のファイル）"
        for tile in nearest(catalog.tiles, to: center, limit: maxTiles) {
            let f = base.appendingPathComponent("\(tile.id).usdz")
            guard let data = try? Data(contentsOf: f) else {
                result.failures.append("\(tile.id): \(f.lastPathComponent) が無い")
                continue
            }
            if let p = place(tile: tile, data: data, fetchMs: 0, frame: frame) { result.placed.append(p) }
            else { result.failures.append("\(tile.id): SceneKit が読めません") }
        }
        result.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        guard !result.placed.isEmpty else {
            Perf.log("Scene3DTiles: 手元のファイルから1枚も置けなかった（\(result.failures.joined(separator: " / "))）")
            return nil
        }
        Perf.log(String(format: "Scene3DTiles(手元): %d枚 三角%d ノード%d 計%.0fms",
                        result.placed.count, result.triangles, result.nodeCount, result.totalMs))
        return result
    }
}
