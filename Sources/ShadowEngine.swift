import Foundation
import MapKit

/// 建物の底面を、太陽の反対側へ「高さ ÷ tan(太陽高度)」だけ押し出して影の輪郭を作る。
/// 色は付けない（グレーの濃淡だけ）。
enum ShadowEngine {

    struct Result {
        let polygons: [MKPolygon]
        /// 画面に出す用の、影を落とした太陽の位置
        let sun: SolarPosition
    }

    /// 影の形を作る。太陽が地平線の下、または低すぎる（影が長すぎて意味がない）ときは空を返す。
    static func shadows(buildings: [Building], date: Date,
                        latitude: Double, longitude: Double) -> Result {
        let sun = SolarPosition.at(date: date, latitude: latitude, longitude: longitude)
        guard sun.altitudeDeg > 3 else { return Result(polygons: [], sun: sun) }

        let tanAlt = tan(sun.altitudeDeg * .pi / 180)
        // 影が伸びる方向＝太陽の方位の反対
        let dirRad = (sun.azimuthDeg + 180) * .pi / 180
        let mPerLat = 111_320.0

        var polys: [MKPolygon] = []
        polys.reserveCapacity(buildings.count)

        for b in buildings {
            guard b.footprint.count >= 3, b.height_m > 0 else { continue }
            let length = min(b.height_m / tanAlt, 1200)   // 日の出直後の無限長を切る
            let dEast = length * sin(dirRad)
            let dNorth = length * cos(dirRad)

            let lat0 = b.footprint[0][0]
            let mPerLon = 111_320.0 * cos(lat0 * .pi / 180)

            var pts: [CGPoint] = []
            pts.reserveCapacity(b.footprint.count * 2)
            for p in b.footprint where p.count >= 2 {
                let x = p[1] * mPerLon        // 経度→m（建物1棟のなかでは一定の係数でよい）
                let y = p[0] * mPerLat        // 緯度→m
                pts.append(CGPoint(x: x, y: y))
                pts.append(CGPoint(x: x + dEast, y: y + dNorth))
            }
            let hull = convexHull(pts)
            guard hull.count >= 3 else { continue }

            var coords = hull.map { pt in
                CLLocationCoordinate2D(latitude: pt.y / mPerLat, longitude: pt.x / mPerLon)
            }
            polys.append(MKPolygon(coordinates: &coords, count: coords.count))
        }
        return Result(polygons: polys, sun: sun)
    }

    /// コースの線を一定間隔で刻んで、影の中に入っている割合を出す（その時刻の日陰率）。
    static func shadeRatio(course: Course, shadows: [MKPolygon], stepMeters: Double = 15) -> Double? {
        let coords = course.coordinates
        guard coords.count >= 2, !shadows.isEmpty else { return nil }

        // 影のポリゴンを緯度経度の多角形として持ち直す（点の内外判定に使う）
        let rings: [(bbox: MKMapRect, pts: [CLLocationCoordinate2D])] = shadows.map { poly in
            let n = poly.pointCount
            let buf = UnsafeMutablePointer<CLLocationCoordinate2D>.allocate(capacity: n)
            defer { buf.deallocate() }
            poly.getCoordinates(buf, range: NSRange(location: 0, length: n))
            return (poly.boundingMapRect, Array(UnsafeBufferPointer(start: buf, count: n)))
        }

        var samples: [CLLocationCoordinate2D] = []
        for i in 0..<(coords.count - 1) {
            let a = coords[i], b = coords[i + 1]
            let d = CourseRepository.meters(a.latitude, a.longitude, b.latitude, b.longitude)
            let n = max(1, Int(d / stepMeters))
            for k in 0..<n {
                let t = Double(k) / Double(n)
                samples.append(.init(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                     longitude: a.longitude + (b.longitude - a.longitude) * t))
            }
        }
        guard !samples.isEmpty else { return nil }

        var shaded = 0
        for s in samples {
            let mp = MKMapPoint(s)
            for r in rings where r.bbox.contains(mp) {
                if pointInPolygon(s, r.pts) { shaded += 1; break }
            }
        }
        return Double(shaded) / Double(samples.count)
    }

    // MARK: - 幾何

    private static func pointInPolygon(_ p: CLLocationCoordinate2D,
                                       _ poly: [CLLocationCoordinate2D]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.latitude > p.latitude) != (b.latitude > p.latitude) {
                let x = (b.longitude - a.longitude) * (p.latitude - a.latitude)
                        / (b.latitude - a.latitude) + a.longitude
                if p.longitude < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Andrew's monotone chain
    private static func convexHull(_ input: [CGPoint]) -> [CGPoint] {
        guard input.count >= 3 else { return input }
        let pts = input.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = []
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }
        var upper: [CGPoint] = []
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }
        lower.removeLast(); upper.removeLast()
        return lower + upper
    }
}
