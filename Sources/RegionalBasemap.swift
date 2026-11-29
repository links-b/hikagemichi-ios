import MapKit

/// MapKit is the camera and renderer host. Its underlying map is covered by
/// opaque tiles drawn from the authenticated AWS vector-tile endpoint.
final class RegionalBasemap: MKTileOverlay {
    private let source: Source?
    private let onError: (Error) -> Void
    private let store = VectorTileStore()
    private static let canvasSize = 256

    static func catalogKey(_ catalog: RegionalAPI.OSMCatalog?) -> [String] {
        guard let catalog else { return [] }
        return [catalog.dataset, catalog.source_updated_utc, catalog.schema, catalog.tile_template,
                catalog.minzoom.map(String.init), catalog.maxzoom.map(String.init),
                catalog.format, catalog.scheme].map { $0 ?? "" }
    }

    init(catalog: RegionalAPI.OSMCatalog?, onError: @escaping (Error) -> Void) {
        source = catalog.flatMap(Source.init)
        self.onError = onError
        super.init(urlTemplate: nil)
        // **AWS のタイルで地図を置き換える。** false（＝Apple の地図の上に重ねる）だと
        // 画面の隅に Apple の「Maps / Legal」が出て、Apple 地図アプリに見えてしまう。
        // 置き換えてよいのは、このオーバーレイを**カタログが来てからしか敷かない**
        // （MapScreen.installBasemap のガード）ようにしたから。カタログが無いまま
        // 置き換えると、2026-11-29 に実機で起きたように画面が真っ白になる。
        canReplaceMapContent = true
        tileSize = CGSize(width: Self.canvasSize, height: Self.canvasSize)
        minimumZ = 0
        maximumZ = 22
        if catalog != nil && source == nil {
            DispatchQueue.main.async {
                onError(RegionalAPI.Failure.malformed("AWS 地図タイルのカタログが不正です"))
            }
        }
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, (any Error)?) -> Void) {
        guard let source, let tile = source.tile(for: path) else {
            // 白で塗りつぶさない。何も返さなければ下の Apple の地図が見える。
            result(nil, nil)
            return
        }
        Task {
            do {
                guard let vector = try await store.load(tile.id) else {
                    // そのタイルに中身が無い。塗りつぶさず Apple の地図を見せる。
                    result(nil, nil)
                    return
                }
                result(Self.render(vector, at: tile, scale: path.contentScaleFactor), nil)
            } catch {
                DispatchQueue.main.async { [onError] in onError(error) }
                // 取れなかった1枚のために真っ白にしない。下の Apple の地図に任せる。
                result(nil, nil)
            }
        }
    }

    private struct Source {
        let minZoom: Int
        let maxZoom: Int

        init?(_ catalog: RegionalAPI.OSMCatalog) {
            guard catalog.format == "mvt", catalog.scheme == "xyz",
                  let min = catalog.minzoom, let max = catalog.maxzoom,
                  (0...22).contains(min), (min...22).contains(max) else { return nil }
            minZoom = min
            maxZoom = max
        }

        func tile(for path: MKTileOverlayPath) -> TileCrop? {
            guard (minZoom...22).contains(path.z), path.y >= 0, path.y < 1 << path.z else { return nil }
            let side = 1 << path.z
            let x = (path.x % side + side) % side
            let zoom = min(path.z, maxZoom)
            let shift = path.z - zoom
            let scale = 1 << shift
            return TileCrop(
                id: TileID(z: zoom, x: x >> shift, y: path.y >> shift),
                scale: scale, x: x % scale, y: path.y % scale
            )
        }
    }

    private struct TileID: Hashable {
        let z: Int
        let x: Int
        let y: Int
    }

    private struct TileCrop {
        let id: TileID
        let scale: Int
        let x: Int
        let y: Int
    }

    /// Overzooming can request multiple output tiles for one MVT. Coalesce
    /// concurrent reads; the authenticated URLSession owns HTTP caching.
    private actor VectorTileStore {
        private var inFlight: [TileID: Task<MVT?, Error>] = [:]

        func load(_ id: TileID) async throws -> MVT? {
            if let task = inFlight[id] { return try await task.value }

            let task = Task {
                try await RegionalAPI.osmTile(z: id.z, x: id.x, y: id.y).map(MVT.init)
            }
            inFlight[id] = task
            defer { inFlight[id] = nil }
            return try await task.value
        }
    }

    private struct LayerStyle {
        let layer: String
        let type: UInt64
        let color: UIColor
        var width: CGFloat = 0
    }

    private static let styles: [LayerStyle] = [
        .init(layer: "land", type: 3, color: UIColor(red: 0.90, green: 0.93, blue: 0.87, alpha: 1)),
        .init(layer: "ocean", type: 3, color: UIColor(red: 0.76, green: 0.86, blue: 0.92, alpha: 1)),
        .init(layer: "water_polygons", type: 3, color: UIColor(red: 0.76, green: 0.86, blue: 0.92, alpha: 1)),
        .init(layer: "water_lines", type: 2, color: UIColor(red: 0.68, green: 0.82, blue: 0.91, alpha: 1), width: 1.5),
        .init(layer: "buildings", type: 3, color: UIColor(white: 0.83, alpha: 1)),
        .init(layer: "bridges", type: 3, color: UIColor(white: 0.93, alpha: 1)),
        .init(layer: "street_polygons", type: 3, color: UIColor(white: 0.96, alpha: 1)),
        .init(layer: "streets", type: 2, color: UIColor(white: 0.77, alpha: 1), width: 2.4),
        .init(layer: "streets", type: 2, color: UIColor(white: 0.99, alpha: 1), width: 1.4),
    ]
    private static let labelLayer = "place_labels"
    private static let drawableLayers = Set(styles.map(\.layer) + [labelLayer])
    private static let background = UIColor(red: 0.95, green: 0.95, blue: 0.93, alpha: 1)
    private static let canvas = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)

    private static func image(scale: CGFloat, draw: (CGContext) -> Void) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(3, max(1, scale))
        return UIGraphicsImageRenderer(size: canvas.size, format: format).pngData { renderer in
            let context = renderer.cgContext
            context.setFillColor(background.cgColor)
            context.fill(canvas)
            draw(context)
        }
    }

    private static func render(_ vector: MVT, at crop: TileCrop, scale: CGFloat) -> Data {
        return image(scale: scale) { context in
            context.setLineJoin(.round)
            context.setLineCap(.round)
            for style in styles {
                guard let layer = vector.layers[style.layer] else { continue }
                let pointsToPixels = CGFloat(canvasSize * crop.scale) / CGFloat(layer.extent)
                let offsetX = CGFloat(crop.x * canvasSize), offsetY = CGFloat(crop.y * canvasSize)
                var transform = CGAffineTransform(a: pointsToPixels, b: 0, c: 0,
                                                  d: pointsToPixels, tx: -offsetX, ty: -offsetY)
                let cropBounds = canvas.insetBy(dx: -3, dy: -3).applying(transform.inverted())
                context.setFillColor(style.color.cgColor)
                context.setStrokeColor(style.color.cgColor)
                context.setLineWidth(style.width)
                for feature in layer.features where feature.type == style.type {
                    guard feature.bounds.insetBy(dx: -0.5, dy: -0.5).intersects(cropBounds),
                          let path = feature.path.copy(using: &transform) else { continue }
                    context.addPath(path)
                    if style.type == 3 { context.fillPath(using: .evenOdd) }
                    else { context.strokePath() }
                }
            }
            if let layer = vector.layers[labelLayer] {
                let ratio = CGFloat(canvasSize * crop.scale) / CGFloat(layer.extent)
                let offset = CGPoint(x: crop.x * canvasSize, y: crop.y * canvasSize)
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: UIColor(white: 0.31, alpha: 1)
                ]
                var placements: [CGRect] = []
                for feature in layer.features {
                    guard let label = feature.label else { continue }
                    let p = feature.path.currentPoint
                    let center = CGPoint(x: p.x * ratio - offset.x, y: p.y * ratio - offset.y)
                    guard canvas.contains(center) else { continue }
                    let text = NSAttributedString(string: label, attributes: attributes)
                    let size = text.size()
                    let bounds = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                        width: size.width, height: size.height)
                    let backdrop = bounds.insetBy(dx: -2, dy: -1)
                    guard canvas.contains(backdrop), !placements.contains(where: { $0.intersects(backdrop) }) else { continue }
                    placements.append(backdrop)
                    context.setFillColor(UIColor(white: 1, alpha: 0.8).cgColor)
                    context.fill(backdrop)
                    text.draw(at: bounds.origin)
                }
            }
        }
    }

    /// Minimal Mapbox Vector Tile decoder for the geometry used by the map.
    /// Properties and unsupported layers are skipped as protobuf fields.
    private struct MVT: @unchecked Sendable {
        struct Layer {
            let extent: UInt64
            let features: [Feature]
        }

        struct Feature {
            let type: UInt64
            let path: CGPath
            let bounds: CGRect
            let label: String?
        }

        let layers: [String: Layer]

        init(_ data: Data) throws {
            var wire = Proto(data)
            var layers: [String: Layer] = [:]
            while let field = try wire.field() {
                guard field == Field(3, .bytes) else {
                    try wire.skip(field.wire)
                    continue
                }
                var layer = Proto(try wire.bytes())
                var name: String?
                var extent: UInt64 = 4096
                var features: [ArraySlice<UInt8>] = []
                var keys: [ArraySlice<UInt8>] = []
                var values: [ArraySlice<UInt8>] = []
                while let field = try layer.field() {
                    switch field {
                    case Field(1, .bytes): name = String(decoding: try layer.bytes(), as: UTF8.self)
                    case Field(2, .bytes): features.append(try layer.bytes())
                    case Field(3, .bytes): keys.append(try layer.bytes())
                    case Field(4, .bytes): values.append(try layer.bytes())
                    case Field(5, .varint): extent = try layer.varint()
                    default: try layer.skip(field.wire)
                    }
                }
                if let name, RegionalBasemap.drawableLayers.contains(name) {
                    guard (1...65_536).contains(extent) else { throw invalidTile }
                    let nameIndex = name == labelLayer
                        ? keys.firstIndex { $0.elementsEqual("name".utf8) } : nil
                    let shapes = try features.compactMap { try Self.feature($0, nameIndex: nameIndex, values: values) }
                    layers[name] = Layer(extent: extent, features: shapes)
                }
            }
            self.layers = layers
        }

        static func feature(_ data: ArraySlice<UInt8>, nameIndex: Int?,
                            values: [ArraySlice<UInt8>]) throws -> Feature? {
            var message = Proto(data)
            var type: UInt64?
            var geometry: ArraySlice<UInt8>?
            var tags: ArraySlice<UInt8>?
            while let field = try message.field() {
                switch field {
                case Field(2, .bytes): tags = try message.bytes()
                case Field(3, .varint): type = try message.varint()
                case Field(4, .bytes): geometry = try message.bytes()
                default: try message.skip(field.wire)
                }
            }
            guard let type, (1...3).contains(type), let geometry else { return nil }
            let label = try nameIndex.flatMap { try Self.label(in: tags, key: $0, values: values) }
            if type == 1 && label == nil { return nil }

            let path = CGMutablePath()
            var commands = Proto(geometry)
            var x = 0, y = 0
            while !commands.isEmpty {
                let command = try commands.varint()
                let id = command & 7, count = Int(command >> 3)
                switch id {
                case 1, 2:
                    guard count > 0, count <= commands.remaining / 2 else { throw invalidTile }
                    for _ in 0..<count {
                        x += try commands.zigzag()
                        y += try commands.zigzag()
                        guard (-1_048_576...1_048_576).contains(x),
                              (-1_048_576...1_048_576).contains(y) else { throw invalidTile }
                        let point = CGPoint(x: x, y: y)
                        if id == 1 { path.move(to: point) }
                        else { path.addLine(to: point) }
                    }
                case 7:
                    guard count == 1 else { throw invalidTile }
                    path.closeSubpath()
                default:
                    throw invalidTile
                }
            }
            guard let immutable = path.copy() else { throw invalidTile }
            return Feature(type: type, path: immutable, bounds: immutable.boundingBoxOfPath, label: label)
        }

        static func label(in tags: ArraySlice<UInt8>?, key: Int, values: [ArraySlice<UInt8>]) throws -> String? {
            guard let tags else { return nil }
            var pairs = Proto(tags)
            while !pairs.isEmpty {
                let tag = try pairs.varint()
                guard let value = Int(exactly: try pairs.varint()), values.indices.contains(value) else {
                    throw invalidTile
                }
                guard tag == UInt64(key) else { continue }
                var text = Proto(values[value])
                while let field = try text.field() {
                    if field == Field(1, .bytes) { return String(decoding: try text.bytes().prefix(120), as: UTF8.self) }
                    try text.skip(field.wire)
                }
                return nil
            }
            return nil
        }
    }

    private enum Wire: UInt64 {
        case varint = 0, fixed64 = 1, bytes = 2, fixed32 = 5
    }

    private struct Field: Equatable {
        let number: UInt64
        let wire: Wire
        init(_ number: UInt64, _ wire: Wire) { self.number = number; self.wire = wire }
    }

    private struct Proto {
        private var input: ArraySlice<UInt8>

        init(_ data: Data) { input = Array(data)[...] }
        init(_ input: ArraySlice<UInt8>) { self.input = input }

        var isEmpty: Bool { input.isEmpty }
        var remaining: Int { input.count }

        mutating func field() throws -> Field? {
            if input.isEmpty { return nil }
            let key = try varint()
            let number = key >> 3
            guard number > 0, let wire = Wire(rawValue: key & 7) else { throw invalidTile }
            return Field(number, wire)
        }

        mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard let byte = input.popFirst(), shift < 63 || byte < 2 else { throw invalidTile }
                value |= UInt64(byte & 127) << shift
                if byte & 128 == 0 { return value }
            }
            throw invalidTile
        }

        mutating func zigzag() throws -> Int {
            let value = try varint()
            guard value <= UInt32.max else { throw invalidTile }
            return Int(value >> 1) ^ -Int(value & 1)
        }

        mutating func bytes() throws -> ArraySlice<UInt8> {
            guard let length = Int(exactly: try varint()), length <= input.count else { throw invalidTile }
            let bytes = input.prefix(length)
            input.removeFirst(length)
            return bytes
        }

        mutating func skip(_ wire: Wire) throws {
            switch wire {
            case .varint: _ = try varint()
            case .bytes: _ = try bytes()
            case .fixed32, .fixed64:
                let size = wire == .fixed32 ? 4 : 8
                guard input.count >= size else { throw invalidTile }
                input.removeFirst(size)
            }
        }
    }

    private static var invalidTile: RegionalAPI.Failure {
        .malformed("AWS の地図タイルを読み取れません")
    }
}
