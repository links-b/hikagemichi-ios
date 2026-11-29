import Foundation
import CoreLocation

/// 本番 API の残りのエンドポイント（建物メッシュ・焼いた光・OSM ベクタタイル・テレメトリ）。
///
/// このアプリの画面は MapKit ＋ 同梱 PLATEAU バイナリで描くので、ここは
/// 「api.md の全ルートに型で触れる」ための層。GLB / MVT / KTX2 の**中身は解釈しない**
/// （レンダラを足していないので、バイト列と出どころだけ返す）。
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
        struct Tile: Decodable {
            /// 8桁のメッシュコード（**文字列**。数値で持つと先頭の0が消える）
            let id: String
            let bounds: [Double]?
            let origin: [Double]?
            /// タイル北西角の、東京ローカル平面での位置 `[east, south]`（メートル）
            let origin_world_m: [Double]?
            let buildings: Int?
            let lods: [String: LOD]?
            let building_plans: Plans?
        }
        let dataset: String?
        let source: String?
        let license: String?
        let attribution: String?
        let source_lod: String?
        let mesh_format: String?
        let axis_order: String?
        let unit: String?
        let vertical_reference: String?
        let world_crs: String?
        let world_origin: [Double]?
        let tiles: [Tile]
    }

    /// 建物メッシュの目録。`bbox` を省くと全件。`tiles` が空＝その範囲にタイルが無い。
    static func plateauTiles(bbox: BBox? = nil) async throws -> PlateauCatalog {
        var items: [URLQueryItem] = []
        if let bbox { items.append(URLQueryItem(name: "bbox", value: bbox.query)) }
        return try await getJSON(PlateauCatalog.self, path: "/v1/plateau/tiles", items: items)
    }

    enum MeshLOD: String { case overview, full }

    /// GLB（glTF 2.0 バイナリ）。HTTP の `Content-Encoding: gzip` は URLSession が外すので、
    /// ここに来る時点の先頭4バイトは ASCII `glTF`。そこを確かめてから返す
    /// （gzip のまま渡してレンダラ側で「壊れている」と言われるのを防ぐ）。
    static func plateauMesh(tile: String, lod: MeshLOD = .overview) async throws -> Data {
        let items = [URLQueryItem(name: "tile", value: tile),
                     URLQueryItem(name: "lod", value: lod.rawValue)]
        guard let u = url(path: "/v1/plateau/mesh", items: items) else { throw Failure.unsupported("URL が長すぎます") }
        let (data, http) = try await getRaw(u)
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard ct.contains("gltf") || ct.contains("octet-stream") else {
            throw Failure.malformed("Content-Type が \(ct.isEmpty ? "不明" : ct)")
        }
        guard data.count >= 4, Array(data.prefix(4)) == Array("glTF".utf8) else {
            throw Failure.malformed("GLB の先頭が glTF ではありません（gzip のままの可能性）")
        }
        return data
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
        try await getJSON(LightingSlots.self, path: "/v1/lighting/slots", items: [])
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
        let color: String?
        let texcoord: String?
        let texture_origin: String?
        let material: String?
        let tiles: [Tile]
    }

    static func lightingTiles(slot: String, bbox: BBox? = nil) async throws -> LightingCatalog {
        var items = [URLQueryItem(name: "slot", value: slot)]
        if let bbox { items.append(URLQueryItem(name: "bbox", value: bbox.query)) }
        return try await getJSON(LightingCatalog.self, path: "/v1/lighting/tiles", items: items)
    }

    enum LightingSurface: String { case building, ground }

    /// 焼いたメッシュ（GLB）。`atlas` は目録の値をそのまま渡す（省くと 400）。
    static func lightingMesh(tile: String, surface: LightingSurface, atlas: String) async throws -> Data {
        let items = [URLQueryItem(name: "tile", value: tile),
                     URLQueryItem(name: "surface", value: surface.rawValue),
                     URLQueryItem(name: "atlas", value: atlas)]
        guard let u = url(path: "/v1/lighting/mesh", items: items) else { throw Failure.unsupported("URL が長すぎます") }
        let (data, _) = try await getRaw(u)
        guard data.count >= 4, Array(data.prefix(4)) == Array("glTF".utf8) else {
            throw Failure.malformed("GLB の先頭が glTF ではありません")
        }
        return data
    }

    enum LightingFormat: String { case ktx2, png }

    struct LightingTexture {
        let bytes: Data
        /// `X-Lighting-Atlas`。目録の `atlas` と**一致を確かめてから**メッシュに貼る
        let atlas: String?
        let etag: String?
        let format: LightingFormat
    }

    /// 焼いたテクスチャ。`revision` を付けると1年キャッシュできる（付けないと5分）。
    static func lightingTexture(slot: String, tile: String, surface: LightingSurface,
                                format: LightingFormat = .ktx2,
                                revision: String? = nil) async throws -> LightingTexture {
        var items = [URLQueryItem(name: "slot", value: slot),
                     URLQueryItem(name: "tile", value: tile),
                     URLQueryItem(name: "surface", value: surface.rawValue),
                     URLQueryItem(name: "format", value: format.rawValue)]
        if let revision { items.append(URLQueryItem(name: "revision", value: revision)) }
        guard let u = url(path: "/v1/lighting/texture", items: items) else { throw Failure.unsupported("URL が長すぎます") }
        let (data, http) = try await getRaw(u)
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let wanted = (format == .ktx2) ? "ktx2" : "png"
        guard ct.contains(wanted) else { throw Failure.malformed("Content-Type が \(ct.isEmpty ? "不明" : ct)") }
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
        let attribution: String?
        let license: String?
        let source: String?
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
        try await getJSON(OSMCatalog.self, path: "/v1/osm/tiles", items: [])
    }

    /// 1枚の MVT（protobuf）。**`204` は空タイル**なので nil を返す（エラーにしない）。
    /// `y` は南に向かって増える標準の Web メルカトル XYZ。
    static func osmTile(z: Int, x: Int, y: Int) async throws -> Data? {
        let items = [URLQueryItem(name: "z", value: String(z)),
                     URLQueryItem(name: "x", value: String(x)),
                     URLQueryItem(name: "y", value: String(y))]
        guard let u = url(path: "/v1/osm/tile", items: items) else { throw Failure.unsupported("URL が長すぎます") }
        let (data, http) = try await getRaw(u)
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
