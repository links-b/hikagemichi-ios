import Foundation
import ImageIO
import MapKit

/// 地面用 atlas は Web メルカトルの矩形（WGS84 のカタログ境界）に張り付ける。
final class RegionalGroundTexture: NSObject, MKOverlay {
    struct Viewport: Hashable {
        private static let grid: Double = 1024
        private let column: Range<Int>
        private let row: Range<Int>

        init?(rect: MKMapRect) {
            guard !rect.isNull, !rect.isEmpty,
                  [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite) else { return nil }
            let size = MKMapSize.world.width
            let left = max(0, rect.minX)
            let top = max(0, rect.minY)
            let right = min(size, rect.maxX)
            let bottom = min(size, rect.maxY)
            guard left < right, top < bottom else { return nil }
            column = Int(floor(left / Self.grid))..<Int(ceil(right / Self.grid))
            row = Int(floor(top / Self.grid))..<Int(ceil(bottom / Self.grid))
        }

        var rect: MKMapRect {
            MKMapRect(x: Double(column.lowerBound) * Self.grid,
                      y: Double(row.lowerBound) * Self.grid,
                      width: Double(column.count) * Self.grid,
                      height: Double(row.count) * Self.grid)
        }

        var bounds: RegionalAPI.BBox {
            let nw = MKMapPoint(x: rect.minX, y: rect.minY).coordinate
            let se = MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate
            return RegionalAPI.BBox(west: nw.longitude, south: se.latitude,
                                    east: se.longitude, north: nw.latitude)
        }

        func mapRect(from bounds: [Double]?) -> MKMapRect? {
            guard let bounds, bounds.count == 4, bounds.allSatisfy(\.isFinite),
                  bounds[0] < bounds[2], bounds[1] < bounds[3] else { return nil }
            let nw = CLLocationCoordinate2D(latitude: bounds[3], longitude: bounds[0])
            let se = CLLocationCoordinate2D(latitude: bounds[1], longitude: bounds[2])
            guard CLLocationCoordinate2DIsValid(nw), CLLocationCoordinate2DIsValid(se) else { return nil }
            let topLeft = MKMapPoint(nw), bottomRight = MKMapPoint(se)
            let candidate = MKMapRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x,
                                      height: bottomRight.y - topLeft.y)
            return candidate.intersects(rect) ? candidate : nil
        }

        func pixels(for tileRect: MKMapRect) -> Int {
            let ratio = max(tileRect.width / rect.width, tileRect.height / rect.height)
            return [64, 128, 256, 512, 1024].first { Double($0) >= ratio * 1400 } ?? 1024
        }

        func distance(to tileRect: MKMapRect) -> Double {
            hypot(tileRect.midX - rect.midX, tileRect.midY - rect.midY)
        }
    }

    struct Key: Hashable {
        struct Image: Hashable {
            let slot: String
            let tile: String
            let atlas: String
            let revision: String
        }
        let image: Image
        let pixels: Int
    }

    struct Asset {
        let key: Key
        let rect: MKMapRect
        let etag: String?
        let priority: Double
        init?(tile: RegionalAPI.LightingCatalog.Tile, slot: String, viewport: Viewport) {
            guard let ground = tile.surfaces?.ground, let png = ground.textures?["png"],
                  let revision = png.revision, let atlas = tile.atlas,
                  let rect = viewport.mapRect(from: ground.bounds) else { return nil }
            self.rect = rect
            key = Key(image: Key.Image(slot: slot, tile: tile.tile, atlas: atlas, revision: revision),
                      pixels: viewport.pixels(for: rect))
            etag = png.etag
            priority = viewport.distance(to: rect)
        }
    }

    let key: Key
    let image: CGImage
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    private init(asset: Asset, image: CGImage) {
        key = asset.key
        boundingMapRect = asset.rect
        self.image = image
    }

    static func catalog(slot: String, viewport: Viewport) async throws
        -> (ground: [Asset], buildings: [RegionalBuildingRoof.Source]) {
        let response = try await RegionalAPI.lightingTiles(slot: slot, bbox: viewport.bounds)
        guard response.slot == slot, response.texture_origin?.text == "top-left" else {
            throw RegionalAPI.Failure.malformed("地面テクスチャのスロットまたは画像原点が一致しません")
        }
        let ground = response.tiles.compactMap { Asset(tile: $0, slot: slot, viewport: viewport) }
            .sorted { $0.priority < $1.priority }
        let buildings = response.tiles.compactMap { RegionalBuildingRoof.Source(tile: $0, viewport: viewport) }
            .sorted { viewport.distance(to: $0.rect) < viewport.distance(to: $1.rect) }
        return (ground, buildings)
    }

    static func load(_ asset: Asset, revision: UUID) async throws -> RegionalGroundTexture {
        let key = asset.key
        let response = try await RegionalAssetBudget.shared.fetch(revision: revision) {
            try await RegionalAPI.lightingTexture(slot: key.image.slot, tile: key.image.tile, surface: .ground,
                                                  format: .png, revision: key.image.revision, expectedETag: asset.etag)
        }
        guard response.atlas == key.image.atlas else {
            throw RegionalAPI.Failure.malformed("地面テクスチャの atlas が目録と一致しません")
        }
        guard let source = CGImageSourceCreateWithData(response.bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: key.pixels
              ] as CFDictionary) else {
            throw RegionalAPI.Failure.malformed("地面テクスチャの PNG を展開できません")
        }
        return RegionalGroundTexture(asset: asset, image: image)
    }
}

final class RegionalGroundTextureRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let tile = overlay as? RegionalGroundTexture else { return }
        let bounds = rect(for: tile.boundingMapRect)
        context.saveGState()
        context.clip(to: rect(for: mapRect))
        context.setAlpha(0.76)
        context.translateBy(x: 0, y: bounds.minY + bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(tile.image, in: bounds)
        context.restoreGState()
    }
}
