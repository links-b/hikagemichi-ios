import Foundation
import CoreLocation

extension Course {
    /// コースの始点からそのスポットまで、線に沿った距離（m）。
    func distanceAlongRoute(to spot: Spot) -> Double? {
        let coords = coordinates
        guard coords.count >= 2 else { return nil }

        var best = (dist: Double.greatestFiniteMagnitude, along: 0.0)
        var cumulative = 0.0
        for i in 0..<(coords.count - 1) {
            let a = coords[i], b = coords[i + 1]
            let segLen = CourseRepository.meters(a.latitude, a.longitude, b.latitude, b.longitude)
            // 線分上に落とす（平面近似）
            let mLon = 111_320.0 * cos(a.latitude * .pi / 180)
            let ax = 0.0, ay = 0.0
            let bx = (b.longitude - a.longitude) * mLon, by = (b.latitude - a.latitude) * 111_320.0
            let px = (spot.lon - a.longitude) * mLon, py = (spot.lat - a.latitude) * 111_320.0
            let len2 = (bx - ax) * (bx - ax) + (by - ay) * (by - ay)
            let t = len2 == 0 ? 0 : max(0, min(1, (px * bx + py * by) / len2))
            let qx = bx * t, qy = by * t
            let d = ((px - qx) * (px - qx) + (py - qy) * (py - qy)).squareRoot()
            if d < best.dist { best = (d, cumulative + segLen * t) }
            cumulative += segLen
        }
        return best.along
    }

    /// 歩き（分速 75m）での所要分。
    func walkMinutes(to spot: Spot) -> Int? {
        if let m = spot.arrive_min { return m }
        guard let d = distanceAlongRoute(to: spot) else { return nil }
        return max(0, Int((d / 75.0).rounded()))
    }
}

enum Fmt {
    static func meters(_ m: Double?) -> String {
        guard let m else { return "—" }
        return m < 1000 ? "\(Int(m.rounded()))m" : String(format: "%.1fkm", m / 1000)
    }
    static func minutes(_ v: Int?) -> String {
        guard let v else { return "—" }
        return v == 0 ? "出発地点" : "徒歩\(v)分"
    }
    static func percent(_ r: Double?) -> String {
        guard let r else { return "—" }
        return "\(Int((r * 100).rounded()))%"
    }
}
