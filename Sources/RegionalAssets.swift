import Foundation
import CoreLocation

/// 本番 API の残りのエンドポイント（建物メッシュ・焼いた光・OSM ベクタタイル・テレメトリ）。
extension RegionalAPI {

    /// bbox は **west,south,east,north**（経度が先）。
    /// `hikagemichi-data` 側の bbox は south,west,north,east（緯度が先）なので、
    /// そのまま渡すと黙って別の場所を引く。
    struct BBox {
        let west, south, east, north: Double
        var query: String { "\(deg(west)),\(deg(south)),\(deg(east)),\(deg(north))" }

        /// 緯度が先の並び（hikagemichi-data / shade/plateau_bbox.json）から作る
        static func fromLatFirst(_ v: [Double]) -> BBox? {
            guard v.count >= 4 else { return nil }
            return BBox(west: v[1], south: v[0], east: v[3], north: v[2])
        }
    }

    // MARK: - PLATEAU

    /// 何が入っているか分からない値（オブジェクトだったり文字列だったり配列だったり）。
    /// **実物を見ずに `String?` で受けると、1箇所の型違いで応答まるごと読めなくなる。**
    /// 2026-11-29 の実通信で `axis_order`（配列）・`color`（オブジェクト）・`source`
    /// （オブジェクト）の3つを踏んだので、カタログ系の説明文はこの型で受ける。
    struct LooseValue: Decodable, CustomStringConvertible {
        let text: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(String.self) { text = v; return }
            if let v = try? c.decode([String].self) { text = v.joined(separator: ","); return }
            if let v = try? c.decode(Double.self) { text = String(v); return }
            if let v = try? c.decode(Bool.self) { text = String(v); return }
            if let v = try? c.decode([String: String].self) {
                text = v.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " / ")
                return
            }
            // それ以外（入れ子のオブジェクト等）は中身を見ない。読めなくして落とすよりマシ。
            text = "（詳細あり）"
        }
        var description: String { text }
    }

    struct PlateauCatalog: Decodable {
        struct LOD: Decodable {
            let bytes: Int?
            let decoded_bytes: Int?
            let etag: String?
            let vertices: Int?
            let triangles: Int?
            let path: String?
        }
        struct Plans: Decodable {
            let features: Int?
            let bytes: Int?
            let etag: String?
            let path: String?
        }
        /// 2026-11-29（PR #68）から増えた、麻布台の地物（横断歩道・階段・信号・出入口・
        /// 駅出口・エレベーター・多機能トイレ）を PLATEAU のメッシュに載せた層の素性。
        struct StreetObjectLayer: Decodable {
            let id: String?
            let source: String?
            let source_revision: String?
            let attribution: String?
            let geometry: String?
            let vertical_reference: String?
            let openstreetmap_license: String?
            let placement: String?
            let osm_pbf_sha256: String?
        }

        struct Tile: Decodable {
            /// 8桁のメッシュコード（**文字列**。数値で持つと先頭の0が消える）
            let id: String
            let bounds: [Double]?
            /// **メッシュのアンカー**（WGS84 `[経度, 緯度]`）。
            /// 2026-11-29 までは「タイル北西角」だったが、**タイル境界が広がっても
            /// 動かない点**に意味が変わった。置き場所にはこちらを使う。
            let origin: [Double]?
            /// 同じアンカーの、東京ローカル平面での位置 `[east, south]`（メートル）
            let origin_world_m: [Double]?
            let buildings: Int?
            /// そのタイルに載っている地物の件数（PR #68 から・無いタイルもある）
            let street_objects: Int?
            let lods: [String: LOD]?
            let building_plans: Plans?
        }
        let dataset: String?
        let source: LooseValue?
        let license: String?
        let attribution: String?
        let source_lod: String?
        let mesh_format: String?
        let axis_order: [String]?
        let unit: String?
        let vertical_reference: String?
        let world_crs: String?
        let world_origin: [Double]?
        /// 地物の層（PR #68）。出典の文字列は**そのまま画面に出す**（書き換えない）
        let street_object_layer: StreetObjectLayer?
        let tiles: [Tile]
    }

    /// 建物メッシュの目録。`bbox` を省くと全件。`tiles` が空＝その範囲にタイルが無い。
    static func plateauTiles(bbox: BBox? = nil) async throws -> PlateauCatalog {
        var items: [URLQueryItem] = []
        if let bbox { items.append(URLQueryItem(name: "bbox", value: bbox.query)) }
        let query = items
        return try await RegionalAssetBudget.shared.fetch {
            try await getJSON(PlateauCatalog.self, path: "/v1/plateau/tiles", items: query)
        }
    }

    enum MeshLOD: String { case overview, full }

    static func plateauMesh(tile: String, lod: MeshLOD = .overview, expectedETag: String? = nil) async throws -> Data {
        let items = [URLQueryItem(name: "tile", value: tile),
                     URLQueryItem(name: "lod", value: lod.rawValue)]
        return try await usdzMesh(path: "/v1/plateau/mesh", items: items, expectedETag: expectedETag)
    }

    /// 建物の2D輪郭（GeoJSON）。位置は **経度,緯度**。
    struct BuildingFootprints: Decodable {
        struct Feature: Decodable {
            struct Props: Decodable {
                let geometry_source: String?        // lod0FootPrint / lod0RoofEdge
                let measured_height_m: Double?      // 使える高さが元にある時だけ
            }
            let id: String?
            let geometry: GeoJSONGeometry?
            let properties: Props?
        }
        let features: [Feature]
    }

    static func plateauBuildings(tile: String) async throws -> BuildingFootprints {
        try await getJSON(BuildingFootprints.self, path: "/v1/plateau/buildings",
                          items: [URLQueryItem(name: "tile", value: tile)])
    }

    // MARK: - 焼いた光（baked lighting）

    struct LightingSlots: Decodable { let slots_utc: [String] }

    /// 焼いた光のスロット一覧。**環境スナップショットのスロットとは別**
    /// （リストに在る環境スロットに焼いた光が無いことがある）。焼いた絵を出すならこちらが先。
    static func lightingSlots() async throws -> LightingSlots {
        try await RegionalAssetBudget.shared.fetch {
            try await getJSON(LightingSlots.self, path: "/v1/lighting/slots", items: [])
        }
    }

    struct LightingCatalog: Decodable {
        struct TextureEntry: Decodable {
            let path: String?
            let bytes: Int?
            let etag: String?
            let width: Int?
            let height: Int?
            let compression: String?
            let mip_levels: Int?

            var revision: String? {
                URLComponents(string: path ?? "")?.queryItems?.first { $0.name == "revision" }?.value
            }
        }
        struct MeshEntry: Decodable {
            let path: String?
            let bytes: Int?
            let etag: String?
        }
        struct Surface: Decodable {
            let width: Int?
            let height: Int?
            let bounds: [Double]?
            let valid_texels: Int?
            let mesh: MeshEntry?
            let textures: [String: TextureEntry]?    // "ktx2" / "png"
        }
        struct Surfaces: Decodable {
            let building: Surface?
            let ground: Surface?
        }
        struct Weather: Decodable {
            let source: String?       // himawari / jma-msm-cloud-cover / clear-sky
            let observed: String?
        }
        struct Tile: Decodable {
            let tile: String
            /// 64桁小文字16進のアトラス版。メッシュとテクスチャを結びつける鍵
            let atlas: String?
            let bounds: [Double]?
            let origin_world_m: [Double]?
            let world_crs: String?
            let axes: [String]?
            let source_lod: String?
            let mesh_detail: String?
            let texcoord: String?
            let method: String?
            let samples_per_texel: Int?
            let maximum_diffuse_bounces: Int?
            let context_m: Double?
            let weather: Weather?
            let surfaces: Surfaces?
        }
        let slot: String?
        let time_utc: String?
        let model: String?
        let mesh_format: String?
        /// 実物は `{"output_space":"sRGB","tone_mapping":"reinhard",…}` の**オブジェクト**
        let color: LooseValue?
        let texcoord: LooseValue?
        let texcoord_origin: String?
        let texture_origin: LooseValue?
        let material: LooseValue?
        let tiles: [Tile]
    }

    static func lightingTiles(slot: String, bbox: BBox? = nil) async throws -> LightingCatalog {
        var items = [URLQueryItem(name: "slot", value: slot)]
        if let bbox { items.append(URLQueryItem(name: "bbox", value: bbox.query)) }
        let query = items
        return try await RegionalAssetBudget.shared.fetch {
            try await getJSON(LightingCatalog.self, path: "/v1/lighting/tiles", items: query, timeout: slowTimeout)
        }
    }

    enum LightingSurface: String { case building, ground }

    /// `atlas` はメッシュとテクスチャが共有する目録の版。
    static func lightingMesh(tile: String, surface: LightingSurface, atlas: String,
                             expectedETag: String? = nil) async throws -> Data {
        let items = [URLQueryItem(name: "tile", value: tile),
                     URLQueryItem(name: "surface", value: surface.rawValue),
                     URLQueryItem(name: "atlas", value: atlas)]
        return try await usdzMesh(path: "/v1/lighting/mesh", items: items, atlas: atlas, expectedETag: expectedETag)
    }

    private static func usdzMesh(path: String, items: [URLQueryItem], atlas: String? = nil,
                                 expectedETag: String? = nil) async throws -> Data {
        let query = items + [URLQueryItem(name: "format", value: "usdz")]
        guard let url = url(path: path, items: query) else { throw Failure.unsupported("URL が長すぎます") }
        let (data, http) = try await getRaw(url, timeout: slowTimeout)
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?
            .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard http.statusCode == 200, contentType == "model/vnd.usdz+zip" else {
            throw Failure.malformed("USDZ の応答が不正です（HTTP \(http.statusCode)、\(contentType ?? "Content-Type 不明")）")
        }
        // URLSession は HTTP gzip を展開する。本文は USDZ の ZIP ローカルヘッダから始まる。
        guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
            throw Failure.malformed("USDZ の ZIP ヘッダがありません")
        }
        if let atlas, http.value(forHTTPHeaderField: "X-Lighting-Atlas") != atlas {
            throw Failure.malformed("照明メッシュの atlas が目録と一致しません")
        }
        try validateAssetETag(expectedETag, response: http)
        return data
    }

    private static func validateAssetETag(_ expected: String?, response: HTTPURLResponse) throws {
        guard let expected else { return }
        let quotes = CharacterSet(charactersIn: "\"")
        let actual = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: quotes)
        guard actual == expected.trimmingCharacters(in: quotes) else {
            throw Failure.malformed("アセットの ETag が目録と一致しません")
        }
    }

    enum LightingFormat: String { case ktx2, png }

    struct LightingTexture {
        let bytes: Data
        /// `X-Lighting-Atlas`。目録の `atlas` と**一致を確かめてから**メッシュに貼る
        let atlas: String?
        let etag: String?
        let format: LightingFormat
    }

    /// 焼いたテクスチャ。版が指定されていれば、カタログが示す画像を取得する。
    static func lightingTexture(slot: String, tile: String, surface: LightingSurface,
                                format: LightingFormat = .ktx2,
                                revision: String? = nil, expectedETag: String? = nil) async throws -> LightingTexture {
        var items = [URLQueryItem(name: "slot", value: slot),
                     URLQueryItem(name: "tile", value: tile),
                     URLQueryItem(name: "surface", value: surface.rawValue),
                     URLQueryItem(name: "format", value: format.rawValue)]
        if let revision { items.append(URLQueryItem(name: "revision", value: revision)) }
        guard let u = url(path: "/v1/lighting/texture", items: items) else { throw Failure.unsupported("URL が長すぎます") }
        let cachePolicy: URLRequest.CachePolicy = revision == nil ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
        let (data, http) = try await getRaw(u, timeout: slowTimeout, cachePolicy: cachePolicy)
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?
            .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard http.statusCode == 200, contentType == "image/\(format.rawValue)", !data.isEmpty else {
            throw Failure.malformed("照明テクスチャの応答が不正です（HTTP \(http.statusCode)、\(contentType ?? "Content-Type 不明")）")
        }
        try validateAssetETag(expectedETag, response: http)
        return LightingTexture(bytes: data,
                               atlas: http.value(forHTTPHeaderField: "X-Lighting-Atlas"),
                               etag: http.value(forHTTPHeaderField: "ETag"),
                               format: format)
    }

    // MARK: - OSM ベクタタイル

    struct OSMCatalog: Decodable {
        struct VectorLayer: Decodable {
            let id: String?
            let fields: [String: String]?
        }
        let dataset: String?
        let attribution: LooseValue?
        let license: LooseValue?
        let source: LooseValue?
        let source_updated_utc: String?
        let format: String?
        let scheme: String?
        let schema: String?
        let bounds: [Double]?
        let minzoom: Int?
        let maxzoom: Int?
        let vector_layers: [VectorLayer]?
        let tile_template: String?
    }

    static func osmTiles() async throws -> OSMCatalog {
        try await RegionalAssetBudget.shared.fetch {
            try await getJSON(OSMCatalog.self, path: "/v1/osm/tiles", items: [])
        }
    }

    /// 1枚の MVT（protobuf）。**`204` は空タイル**なので nil を返す（エラーにしない）。
    /// `y` は南に向かって増える標準の Web メルカトル XYZ。
    static func osmTile(z: Int, x: Int, y: Int) async throws -> Data? {
        let items = [URLQueryItem(name: "z", value: String(z)),
                     URLQueryItem(name: "x", value: String(x)),
                     URLQueryItem(name: "y", value: String(y))]
        guard let u = url(path: "/v1/osm/tile", items: items) else { throw Failure.unsupported("URL が長すぎます") }
        let (data, http) = try await RegionalAssetBudget.shared.fetch {
            try await getRaw(u, cachePolicy: .useProtocolCachePolicy)
        }
        if http.statusCode == 204 || data.isEmpty { return nil }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard ct.contains("vector-tile") || ct.contains("octet-stream") else {
            throw Failure.malformed("Content-Type が \(ct.isEmpty ? "不明" : ct)")
        }
        return data
    }

    // MARK: - テレメトリ（既定では送らない）

    /// 1m のセル番号を 2,000 で切り下げ除算した `[coarse_row, coarse_col]`（どちらも 0...149）。
    /// 東京ローカル平面の式は api.md の「Coordinate systems」。
    static func coarseCell(_ c: CLLocationCoordinate2D) -> [Int]? {
        let a = 6_378_137.0
        let lon0 = 139.76713 * .pi / 180, lat0 = 35.68124 * .pi / 180
        let R = a * cos(lat0)
        let lam = c.longitude * .pi / 180, phi = c.latitude * .pi / 180
        let x = R * (lam - lon0)
        let z = R * (asinh(tan(lat0)) - asinh(tan(phi)))
        let col = Int(floor(x + 180_000)), row = Int(floor(z + 170_000))
        guard (0..<300_000).contains(col), (0..<300_000).contains(row) else { return nil }
        let cr = row / 2000, cc = col / 2000
        guard (0...149).contains(cr), (0...149).contains(cc) else { return nil }
        return [cr, cc]
    }

    private static let telemetryKey = "regional.telemetry.optin"

    /// **明示的なオプトインが無い限り送らない**（既定 false）。
    static var telemetryOptIn: Bool {
        get { UserDefaults.standard.bool(forKey: telemetryKey) }
        set { UserDefaults.standard.set(newValue, forKey: telemetryKey) }
    }

    private struct LocationEvent: Encodable {
        let event = "location"
        let consent = true
        let client = "ios"
        let cell: [Int]
    }
    private struct RouteSearchEvent: Encodable {
        let event = "route_search"
        let consent = true
        let client = "ios"
        let origin: [Int]
        let destination: [Int]
        let profile: String
    }

    /// 結果が分からない時は**再送しない**（同じ集計を二重に増やす。api.md）。
    /// 失敗しても画面の流れは止めない＝呼ぶ側は投げ捨ててよい。
    @discardableResult
    private static func postTelemetry<T: Encodable>(_ body: T) async -> Bool {
        guard telemetryOptIn, let session = session(),
              let u = url(path: "/v1/telemetry", items: []) else { return false }
        guard let data = try? JSONEncoder().encode(body), data.count <= 384 else { return false }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        req.httpBody = data        // ストリームにしない・圧縮しない・100-continue を使わない
        req.timeoutInterval = timeout
        guard let (_, resp) = try? await session.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 202
    }

    static func reportLocation(_ c: CLLocationCoordinate2D) async {
        guard let cell = coarseCell(c) else { return }       // 範囲外は送らない
        await postTelemetry(LocationEvent(cell: cell))
    }

    static func reportRouteSearch(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                                  profile: WalkingProfile) async {
        guard let o = coarseCell(from), let d = coarseCell(to) else { return }
        await postTelemetry(RouteSearchEvent(origin: o, destination: d, profile: profile.rawValue))
    }
}

/// GeoJSON の geometry（Polygon / MultiPolygon / LineString / Point を同じ型で持つ）。
/// 位置は必ず **経度, 緯度**。
struct GeoJSONGeometry: Decodable {
    let type: String
    /// 入れ子の深さが型ごとに違うので、数値の木として持つ
    let coordinates: Nested

    enum Nested: Decodable {
        case number(Double)
        case list([Nested])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Double.self) { self = .number(v); return }
            if let v = try? c.decode([Nested].self) { self = .list(v); return }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "座標として読めません")
        }

        /// 深さ2の `[[lon, lat], ...]` を取り出す（Polygon の外周・LineString）
        var ringsOfCoordinates: [[CLLocationCoordinate2D]] {
            func ring(_ n: Nested) -> [CLLocationCoordinate2D]? {
                guard case .list(let pts) = n else { return nil }
                var out: [CLLocationCoordinate2D] = []
                for p in pts {
                    guard case .list(let xy) = p, xy.count >= 2,
                          case .number(let lon) = xy[0], case .number(let lat) = xy[1] else { return nil }
                    out.append(.init(latitude: lat, longitude: lon))   // 緯度は [1]
                }
                return out.isEmpty ? nil : out
            }
            guard case .list(let top) = self else { return [] }
            if let r = ring(self) { return [r] }
            var out: [[CLLocationCoordinate2D]] = []
            for n in top {
                if let r = ring(n) { out.append(r) }
                else if case .list(let inner) = n {
                    for m in inner { if let r = ring(m) { out.append(r) } }
                }
            }
            return out
        }
    }
}

// MARK: - 全エンドポイントの疎通確認（`-probeapi`）

extension RegionalAPI {
    /// api.md の全ルートを1回ずつ叩いて、返ってきた中身の要点だけログに出す。
    /// **画面からは呼ばない**（起動引数 `-probeapi` の時だけ）。
    /// 「型は書いたが本当に読めるのか」を実通信で確かめるため。
    static func probeAll() async {
        guard isEnrolled else { Perf.log("probe: 証明書が無いので叩かない"); return }
        func ok(_ name: String, _ body: @escaping () async throws -> String) async {
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let s = try await body()
                Perf.log(String(format: "probe %@ %.0fms → %@", name, (CFAbsoluteTimeGetCurrent() - t0) * 1000, s))
            } catch {
                let f = (error as? Failure) ?? classify(error)
                Perf.log(String(format: "probe %@ %.0fms × %@", name, (CFAbsoluteTimeGetCurrent() - t0) * 1000, f.description))
            }
        }
        let here = CLLocationCoordinate2D(latitude: 35.6618, longitude: 139.7421)
        let there = CLLocationCoordinate2D(latitude: 35.660452, longitude: 139.729282)
        var slot: String? = nil
        var tile: String? = nil
        var lightingSlot: String? = nil
        var lightingTile: LightingCatalog.Tile? = nil

        await ok("/v1/grid") { let g = try await grid(); return "cell \(g.cell_m ?? 0)m shape \(g.raster_shape ?? [])" }
        await ok("/v1/snapshots") { let s = try await snapshots(); slot = s.latest; return "\(s.slots_utc.count)本 最新 \(s.latest ?? "-")" }
        await ok("/v1/snapshot") {
            guard let slot else { throw Failure.unsupported("公開スロットがありません") }
            let p = try await snapshot(slot: slot)
            return "\(p.slot_utc ?? "-") 衛星雲=\(p.satellite_cloud.map(String.init) ?? "不明") 風=\(p.wind_model?.method ?? "不明")"
        }
        await ok("/v1/samples") {
            let r = try await samples(points: [here, there], slot: slot)
            return r.samples.map {
                "UV \($0.uv_percent.map(String.init) ?? "不明")%/日射 \($0.direct_solar_w_m2.map(String.init) ?? "不明")/風 \($0.vertical_wind_mm_s.map(String.init) ?? "不明")"
            }.joined(separator: " | ")
        }
        await ok("/v1/region") {
            let r = try await region(slot: slot, layer: .solar, height: 64, width: 64, center: here)
            return "\(r.height)x\(r.width) row \(r.row) col \(r.col) \(r.layer.units)"
        }
        await ok("/v1/places/search") {
            let p = try await searchPlaces("東京タワー", limit: 3, near: here)
            return p.places.map { "\($0.name)(\($0.kind) \($0.distanceM.map { Int($0) }.map(String.init) ?? "?")m)" }.joined(separator: ", ")
        }
        await ok("/v1/routes/walking") {
            let r = try await walkingRoute(from: here, to: there, profile: .walking)
            return "\(Int(r.properties?.distance_m ?? 0))m \(Int((r.properties?.estimated_duration_s ?? 0) / 60))分 頂点\(r.coordinates.count) 出典 \(r.source?.label ?? "-")"
        }
        await ok("/v1/routes/walking?profile=shade") {
            let r = try await walkingRoute(from: here, to: there, profile: .shade, slot: slot)
            let e = r.properties?.environment
            return "\(e?.selection_state ?? "-") 目的\(e?.objectives_compared ?? []) 別経路=\(e?.selected_alternative.map(String.init) ?? "不明") 日陰 \(e?.metrics?.low_direct_sun_fraction.map { String(format: "%.3f", $0) } ?? "不明")"
        }
        await ok("/v1/routes/walking/explore(one_way)") {
            let r = try await explore(from: here, distanceM: 1200, mode: .one_way)
            return "\(Int(r.properties?.distance_m ?? 0))m 選び方 \(r.destination_selection ?? "-") 候補\(r.landmarks?.count ?? 0)件"
        }
        await ok("/v1/routes/walking/explore(loop)") {
            let r = try await explore(from: here, distanceM: 1200, mode: .loop, seed: 42)
            return "\(Int(r.properties?.distance_m ?? 0))m seed \(r.seed.map(String.init) ?? "-")"
        }
        await ok("/v1/plateau/tiles") {
            let c = try await plateauTiles(bbox: BBox(west: 139.735, south: 35.655, east: 139.75, north: 35.67))
            tile = c.tiles.first?.id
            let objs = c.tiles.compactMap { $0.street_objects }.reduce(0, +)
            return "\(c.tiles.count)枚 先頭 \(c.tiles.first?.id ?? "-") 棟数 \(c.tiles.first?.buildings ?? 0)"
                + " 地物 計\(objs)件 層 \(c.street_object_layer?.id ?? "-")"
        }
        await ok("/v1/plateau/mesh") {
            guard let tile else { return "タイルが無いので省略" }
            let d = try await plateauMesh(tile: tile, lod: .overview)
            return "USDZ \(d.count) バイト"
        }
        await ok("/v1/plateau/buildings") {
            guard let tile else { return "タイルが無いので省略" }
            let b = try await plateauBuildings(tile: tile)
            return "\(b.features.count) 棟"
        }
        await ok("/v1/lighting/slots") {
            let l = try await lightingSlots(); lightingSlot = l.slots_utc.first
            return "\(l.slots_utc.count)本 最新 \(l.slots_utc.first ?? "-")"
        }
        await ok("/v1/lighting/tiles") {
            guard let lightingSlot else { return "スロットが無いので省略" }
            let c = try await lightingTiles(slot: lightingSlot,
                                            bbox: BBox(west: 139.735, south: 35.655, east: 139.75, north: 35.67))
            lightingTile = c.tiles.first
            return "\(c.tiles.count)枚 方式 \(c.tiles.first?.method ?? "-") 天気 \(c.tiles.first?.weather?.source ?? "-")"
        }
        await ok("/v1/lighting/mesh") {
            guard let lightingTile, let atlas = lightingTile.atlas,
                  lightingTile.surfaces?.ground?.mesh != nil else { return "省略" }
            let d = try await lightingMesh(tile: lightingTile.tile, surface: .ground, atlas: atlas)
            return "USDZ \(d.count) バイト"
        }
        await ok("/v1/lighting/texture") {
            guard let lightingSlot, let lightingTile else { return "省略" }
            let tex = try await lightingTexture(slot: lightingSlot, tile: lightingTile.tile, surface: .ground, format: .png)
            return "\(tex.format.rawValue) \(tex.bytes.count) バイト atlas \(tex.atlas?.prefix(8) ?? "-")"
        }
        await ok("/v1/osm/tiles") {
            let c = try await osmTiles()
            return "z\(c.minzoom ?? -1)〜\(c.maxzoom ?? -1) 層\(c.vector_layers?.count ?? 0) \(c.dataset ?? "-")"
        }
        await ok("/v1/osm/tile") {
            let d = try await osmTile(z: 14, x: 14552, y: 6451)
            return d == nil ? "204（空タイル）" : "MVT \(d!.count) バイト"
        }
        Perf.log("probe: 終わり")
    }
}
