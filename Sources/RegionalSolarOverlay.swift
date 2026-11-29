import Foundation
import MapKit

/// Coordinate conversion for the AWS raster and USDZ placement.
enum TokyoMapProjection {
    static let worldOrigin = [139.76713, 35.68124] // [lon, lat]
    private static let radians = Double.pi / 180
    private static let radius = 6_378_137 * cos(worldOrigin[1] * radians)
    private static let originY = asinh(tan(worldOrigin[1] * radians))

    static func project(_ coordinate: CLLocationCoordinate2D) -> (east: Double, south: Double) {
        let longitude = coordinate.longitude
        let latitude = coordinate.latitude
        return (
            radius * radians * (longitude - worldOrigin[0]),
            radius * (originY - asinh(tan(latitude * radians)))
        )
    }

    static func unproject(east: Double, south: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: atan(sinh(originY - south / radius)) / radians,
            longitude: worldOrigin[0] + east / radius / radians
        )
    }
}

/// Draws the AWS direct-solar cells as a mask. Missing cells and values above
/// 50 W/m² are transparent.
final class RegionalSolarOverlay: NSObject, MKOverlay {
    struct Window: Hashable {
        static let side = 512
        private static let shape = 300_000
        private static let step = 256
        static let west = -180_000.0
        static let north = -170_000.0

        let row: Int
        let col: Int

        init?(rect: MKMapRect) {
            guard !rect.isNull, !rect.isEmpty else { return nil }
            let center = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
            let (east, south) = TokyoMapProjection.project(center)
            let row = south - Self.north, col = east - Self.west
            guard (0..<Double(Self.shape)).contains(row),
                  (0..<Double(Self.shape)).contains(col) else { return nil }

            // A 512 m window remains below the 24 source-block limit. Align
            // the selection so nearby camera movements reuse the same window.
            func alignedStart(_ position: Double) -> Int {
                let start = Int((position / Double(Self.step)).rounded()) * Self.step - Self.side / 2
                return min(max(start, 0), Self.shape - Self.side)
            }
            self.row = alignedStart(row)
            self.col = alignedStart(col)
        }
    }

    let mask: CGImage
    let boundingMapRect: MKMapRect

    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    private init(mask: CGImage, boundingMapRect: MKMapRect) {
        self.mask = mask
        self.boundingMapRect = boundingMapRect
    }

    static func load(window: Window, slot: String) async throws -> RegionalSolarOverlay {
        let raster = try await RegionalAPI.region(
            slot: slot, layer: .solar, height: Window.side, width: Window.side,
            row: window.row, col: window.col
        )
        try Task.checkCancellation()
        guard raster.slot == slot, raster.row == window.row, raster.col == window.col,
              raster.height == Window.side, raster.width == Window.side else {
            throw RegionalAPI.Failure.malformed("日射ラスタの範囲またはスロットが一致しません")
        }
        guard raster.values.contains(where: { $0 != nil }) else {
            throw RegionalAPI.Failure.unsupported("この範囲の日射データがありません")
        }

        let bytes = Data(raster.values.map { value -> UInt8 in
            // A Core Graphics mask uses 0 for opaque and 255 for transparent.
            guard let value, value <= 50 else { return 255 }
            return 0
        })
        guard let provider = CGDataProvider(data: bytes as CFData),
              let mask = CGImage(maskWidth: raster.width, height: raster.height,
                                 bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: raster.width,
                                 provider: provider, decode: nil, shouldInterpolate: false) else {
            throw RegionalAPI.Failure.malformed("日射ラスタを描画できません")
        }

        let west = Window.west + Double(raster.col), north = Window.north + Double(raster.row)
        let nw = MKMapPoint(TokyoMapProjection.unproject(east: west, south: north))
        let se = MKMapPoint(TokyoMapProjection.unproject(
            east: west + Double(raster.width), south: north + Double(raster.height)
        ))
        return RegionalSolarOverlay(
            mask: mask, boundingMapRect: MKMapRect(x: nw.x, y: nw.y, width: se.x - nw.x, height: se.y - nw.y)
        )
    }
}

final class RegionalSolarRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let solar = overlay as? RegionalSolarOverlay else { return }
        let bounds = rect(for: solar.boundingMapRect)
        context.saveGState()
        // CGImage rows go north to south; invert the Core Graphics image axis
        // to match MapKit's map-point coordinate space.
        context.translateBy(x: 0, y: bounds.midY * 2)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: bounds, mask: solar.mask)
        context.setFillColor(Theme.shadowFillUI.cgColor)
        context.fill(bounds)
        context.restoreGState()
    }
}
