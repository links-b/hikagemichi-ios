import Foundation
import CoreLocation
import MapKit

/// 2点間の「最短ルート」と「日陰ルート」を**端末の中だけ**で出す。
///
/// もとは AWS Lambda の `aws/lambda/route.py` でやっていた計算をそのまま Swift に移した物。
/// **数式と係数は一字も変えていない**（発表資料に「日なた1mは日陰2.6m分」と書いてあるので、
/// `SHADE_DETOUR_K = 1.6` を変えると資料と合わなくなる）:
///
/// - 歩く速さ 66.7 m/分（時速 4km）
/// - 日なたのエッジは `長さ × (1 + 1.6)` のコスト（＝日なた1mが日陰2.6m分）
/// - 遠回りの上限は「出発地からの直線＋目的地への直線」が直線距離の **1.45倍**まで
///   （下限 400m）。これを超えるノードは探索しない
/// - 日陰かどうかは 20m ごとに刻んで、中心線と**左右 5m** の3点を見る（歩道の幅）
/// - 太陽高度 0.5° 以下は「夜」として比べない
///
/// 日なた／日陰の判定は同梱 PLATEAU 79,998 棟（`ShadowEngine`）で、サーバと同じ建物データ。
enum LocalRouter {

    static let walkMPerMin = 66.7
    static let shadeDetourK = 1.6
    static let corridorFactor = 1.45
    static let measureStepM = 20.0
    static let sidewalkHalfWidthM = 5.0
    /// これ以下の太陽高度は「夜」（route.py と同じ）
    static let daylightMinAltitudeDeg = 0.5

    enum Failure: LocalizedError {
        case noGraph
        case outsideGraph
        case tooClose
        case noPath
        var errorDescription: String? {
            switch self {
            case .noGraph:      return "歩行者ネットワークを読めませんでした"
            case .outsideGraph: return "出発地か目的地が歩行者ネットワークの外です"
            case .tooClose:     return "出発地と目的地が近すぎます"
            case .noPath:       return "経路が見つかりません"
            }
        }
    }

    // MARK: - 影の判定（app.py の in_shade をそのまま移した）

    /// その点が建物の影に入っているか。**太陽の方向へ 5m ずつ 260m まで辿り、
    /// その距離で影を落とすのに要る高さ（d × tan(高度)）以上の建物の輪郭に
    /// 当たったら日陰**。`aws/lambda/app.py` の `in_shade` と同じ判定で、
    /// 同じ PLATEAU 79,998 棟を見るので、サーバと同じ答えになる。
    ///
    /// 影を1枚の画像に焼いて点を引く形（`ShadowEngine.field`）も試したが、
    /// 棟数を 30,000 に間引いても**焼くのに 1.8〜3.0 秒**かかり、しかも
    /// 間引いた分サーバと答えが変わった。点を直に判定する方が速くて正確だった
    /// （実測は README の「性能」）。
    final class ShadeOracle {
        let sun: SolarPosition
        private let store: BuildingStore?
        private let tanAlt: Double
        private let sx: Double          // 太陽方向の東成分
        private let sy: Double          // 太陽方向の北成分
        private let mPerLonAtCenter: Double

        /// 5m ごと・260m まで（app.py と同じ）
        private static let stepM = 5.0
        private static let maxDistM = 260.0

        init(sun: SolarPosition, store: BuildingStore?, centerLat: Double) {
            self.sun = sun
            self.store = store
            self.tanAlt = tan(sun.altitudeDeg * .pi / 180)
            self.sx = sin(sun.azimuthDeg * .pi / 180)
            self.sy = cos(sun.azimuthDeg * .pi / 180)
            self.mPerLonAtCenter = WalkGraph.mPerDegLon(centerLat)
        }

        func shaded(_ lat: Double, _ lon: Double) -> Bool {
            // 日の出前・日没後は全面日陰（app.py と同じ）
            if sun.altitudeDeg <= daylightMinAltitudeDeg { return true }
            guard let store else { return false }
            var d = Self.stepM
            var lastCell = -2
            var bucket: ArraySlice<Int32>? = nil
            while d <= Self.maxDistM {
                let needH = Float(d * tanAlt)
                let la = lat + (sy * d) / WalkGraph.mPerDegLat
                let lo = lon + (sx * d) / mPerLonAtCenter
                let ci = store.cellIndex(lat: la, lon: lo)
                if ci != lastCell {
                    lastCell = ci
                    bucket = ci < 0 ? nil : store.cell(lat: la, lon: lo)
                }
                if let bucket {
                    let laE6 = Int32((la * 1e6).rounded())
                    let loE6 = Int32((lo * 1e6).rounded())
                    let laF = Float(la), loF = Float(lo)
                    for idx in bucket {
                        let i = Int(idx)
                        if store.heights[i] < needH { continue }
                        let (miLa, miLo, maLa, maLo) = store.bbox(i)
                        if laF < miLa || laF > maLa || loF < miLo || loF > maLo { continue }
                        if store.footprintContains(i, latE6: laE6, lonE6: loE6) { return true }
                    }
                }
                d += Self.stepM
            }
            return false
        }
    }

    /// 同じ時刻・同じあたりなら作り直さない（作るのは軽いが、建物の読み込みは1回で済ませる）
    private static var cachedOracle: ShadeOracle?
    private static var cachedKey = ""
    private static let cacheLock = NSLock()

    private static func oracle(at date: Date, center: CLLocationCoordinate2D) -> ShadeOracle {
        let key = String(format: "%.0f_%.2f_%.2f", (date.timeIntervalSince1970 / 900).rounded(),
                         center.latitude, center.longitude)
        cacheLock.lock()
        if key == cachedKey, let cachedOracle { cacheLock.unlock(); return cachedOracle }
        cacheLock.unlock()
        let sun = SolarPosition.at(date: date, latitude: center.latitude, longitude: center.longitude)
        let made = ShadeOracle(sun: sun, store: CourseRepository.shared.buildingStore,
                               centerLat: center.latitude)
        cacheLock.lock(); cachedKey = key; cachedOracle = made; cacheLock.unlock()
        return made
    }

    /// 先に建物とグラフを読んでおく（起動直後に背景で1回）。
    /// 押してから読むと最初の1本に 180ms ほど乗る。
    static func prewarm(origin: CLLocationCoordinate2D, at date: Date) {
        WalkGraph.shared.loadIfNeeded()
        _ = CourseRepository.shared.buildingStore
        _ = oracle(at: date, center: origin)
    }

    // MARK: - A*

    /// `edgeCost(エッジ番号, 長さm) -> コスト`。route.py の `_astar` と同じ。
    private static func astar(_ g: WalkGraph, src: Int, dst: Int,
                              corridor: Double?,
                              edgeCost: (Int, Double) -> Double) -> [Int]? {
        let n = g.nodeCount
        guard n > 0 else { return nil }
        let goal = g.coordinate(dst), start = g.coordinate(src)

        var gScore = [Double](repeating: .greatestFiniteMagnitude, count: n)
        var prev = [Int32](repeating: -1, count: n)
        var done = [Bool](repeating: false, count: n)
        gScore[src] = 0

        var heap = Heap()
        heap.push(f: g.meters(from: src, to: dst), g: 0, node: Int32(src))

        while let top = heap.pop() {
            let u = Int(top.node)
            if done[u] { continue }
            done[u] = true
            if u == dst { break }
            let s = Int(g.adjStart[u]), e = Int(g.adjStart[u + 1])
            for k in s..<e {
                let v = Int(g.adjNode[k])
                if done[v] { continue }
                if let corridor {
                    let pv = g.coordinate(v)
                    let d = WalkGraph.meters(start.latitude, start.longitude, pv.latitude, pv.longitude)
                        + WalkGraph.meters(pv.latitude, pv.longitude, goal.latitude, goal.longitude)
                    if d > corridor { continue }
                }
                let ng = top.g + edgeCost(Int(g.adjEdge[k]), Double(g.adjLen[k]))
                if ng < gScore[v] {
                    gScore[v] = ng
                    prev[v] = Int32(u)
                    let pv = g.coordinate(v)
                    let h = WalkGraph.meters(pv.latitude, pv.longitude, goal.latitude, goal.longitude)
                    heap.push(f: ng + h, g: ng, node: Int32(v))
                }
            }
        }
        guard gScore[dst] < .greatestFiniteMagnitude else { return nil }
        var path = [dst]
        while path[path.count - 1] != src {
            let p = Int(prev[path[path.count - 1]])
            if p < 0 { return nil }
            path.append(p)
        }
        return path.reversed()
    }

    /// 二分ヒープ。`Array.sort` で代用すると 33,000 ノードで桁が変わる。
    private struct Heap {
        struct Item { let f: Double; let g: Double; let node: Int32 }
        private var a: [Item] = []
        init() { a.reserveCapacity(4096) }

        mutating func push(f: Double, g: Double, node: Int32) {
            a.append(Item(f: f, g: g, node: node))
            var i = a.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                if a[p].f <= a[i].f { break }
                a.swapAt(p, i); i = p
            }
        }
        mutating func pop() -> Item? {
            guard !a.isEmpty else { return nil }
            let top = a[0]
            let last = a.removeLast()
            if !a.isEmpty {
                a[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < a.count, a[l].f < a[m].f { m = l }
                    if r < a.count, a[r].f < a[m].f { m = r }
                    if m == i { break }
                    a.swapAt(i, m); i = m
                }
            }
            return top
        }
    }

    // MARK: - 計測（route.py の measure）

    private struct Measured {
        var totalM: Double
        var sunM: Double
        var shadeRatio: Double?
        var points: [ShadePoint]
    }

    private static func measure(_ g: WalkGraph, path: [Int], shade: ShadeOracle) -> Measured {
        var pts: [(lat: Double, lon: Double, segLen: Double,
                   a: CLLocationCoordinate2D, b: CLLocationCoordinate2D)] = []
        for i in 0..<(path.count - 1) {
            let a = g.coordinate(path[i]), b = g.coordinate(path[i + 1])
            let d = WalkGraph.meters(a.latitude, a.longitude, b.latitude, b.longitude)
            let n = max(1, Int(d / measureStepM))
            for k in 0..<n {
                let t = Double(k) / Double(n)
                pts.append((a.latitude + (b.latitude - a.latitude) * t,
                            a.longitude + (b.longitude - a.longitude) * t,
                            d / Double(n), a, b))
            }
        }
        guard !pts.isEmpty else { return Measured(totalM: 0, sunM: 0, shadeRatio: nil, points: []) }

        var total = 0.0, sun = 0.0
        var out: [ShadePoint] = []
        out.reserveCapacity(pts.count)
        for p in pts {
            var hit = shade.shaded(p.lat, p.lon)
            if !hit {
                // 歩道の幅を見る（中心線が日なたでも、左右 5m が日陰ならそこを歩ける）
                let mPerLon = WalkGraph.mPerDegLon(p.lat)
                let dx = (p.b.longitude - p.a.longitude) * mPerLon
                let dy = (p.b.latitude - p.a.latitude) * WalkGraph.mPerDegLat
                let norm = (dx * dx + dy * dy).squareRoot()
                let nn = norm == 0 ? 1.0 : norm
                let ox = -dy / nn, oy = dx / nn
                for side in [sidewalkHalfWidthM, -sidewalkHalfWidthM] {
                    if shade.shaded(p.lat + (oy * side) / WalkGraph.mPerDegLat,
                                    p.lon + (ox * side) / mPerLon) {
                        hit = true
                        break
                    }
                }
            }
            total += p.segLen
            if !hit { sun += p.segLen }
            out.append(ShadePoint(lat: p.lat, lon: p.lon, shade: hit))
        }
        return Measured(totalM: total, sunM: sun,
                        shadeRatio: total > 0 ? (total - sun) / total : nil, points: out)
    }

    private static func leg(_ g: WalkGraph, path: [Int], m: Measured) -> RouteComparison.Leg {
        RouteComparison.Leg(coordinates: path.map { g.coordinate($0) },
                            distanceM: m.totalM.rounded(),
                            durationS: (m.totalM / walkMPerMin) * 60,
                            shadePoints: m.points.isEmpty ? nil : m.points,
                            lowDirectSunFraction: m.shadeRatio)
    }

    // MARK: - 本体

    /// 最短と日陰を1回で出す。重いので背景で呼ぶ。
    static func compare(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                        at date: Date) throws -> RouteComparison {
        let g = WalkGraph.shared
        g.loadIfNeeded()
        guard !g.isEmpty else { throw Failure.noGraph }
        guard let s = g.nearestNode(lat: from.latitude, lon: from.longitude),
              let t = g.nearestNode(lat: to.latitude, lon: to.longitude) else {
            throw Failure.outsideGraph
        }
        guard s != t else { throw Failure.tooClose }

        let shade = oracle(at: date, center: from)

        guard let shortest = astar(g, src: s, dst: t, corridor: nil, edgeCost: { _, w in w }) else {
            throw Failure.noPath
        }

        // 夜は日向も日陰も無いので比較しない（route.py と同じ）
        if shade.sun.altitudeDeg <= daylightMinAltitudeDeg {
            let m = measure(g, path: shortest, shade: shade)
            return RouteComparison(source: .onDevice,
                                   headline: "いまは夜間です（日なたはありません）",
                                   shortest: leg(g, path: shortest, m: m), shade: nil,
                                   environment: nil, note: nil,
                                   from: g.coordinate(s), to: g.coordinate(t), slot: nil)
        }

        // エッジが日なたかは1回だけ測って覚える（A* は同じエッジを何度も見る）
        var sunlit = [Int8](repeating: -1, count: g.edgeCount)
        let corridor = max(400.0, g.meters(from: s, to: t) * corridorFactor)
        let shady = astar(g, src: s, dst: t, corridor: corridor) { ei, w in
            var v = sunlit[ei]
            if v < 0 {
                let a = g.coordinate(Int(g.edgeU[ei])), b = g.coordinate(Int(g.edgeV[ei]))
                let midLat = (a.latitude + b.latitude) / 2, midLon = (a.longitude + b.longitude) / 2
                v = shade.shaded(midLat, midLon) ? 0 : 1
                sunlit[ei] = v
            }
            return w * (1.0 + shadeDetourK * Double(v))
        } ?? shortest

        let mShort = measure(g, path: shortest, shade: shade)
        let mShady = measure(g, path: shady, shade: shade)
        let legShort = leg(g, path: shortest, m: mShort)
        let legShady = leg(g, path: shady, m: mShady)

        // --- ここから下は route.py / app.py が作っていた文言そのまま ---
        let same = shortest == shady
        let sunShort = mShort.sunM.rounded(), sunShady = mShady.sunM.rounded()
        var cut: Int? = nil
        if sunShort > 0 {
            cut = Int((100.0 * (sunShort - sunShady) / sunShort).rounded())
        }
        let extraMinutes = ((mShady.totalM - mShort.totalM) / walkMPerMin * 10).rounded() / 10
        let headline = same
            ? "同じ道です（すでに日陰が最短）"
            : "+\(Fmt.minutesOneDecimal(extraMinutes))分で 日なた \(cut ?? 0)%減"

        return RouteComparison(source: .onDevice, headline: headline,
                               shortest: legShort, shade: same ? legShort : legShady,
                               environment: nil,
                               note: noteLine(sunShortM: sunShort, sunShadyM: sunShady,
                                              sun: shade.sun, same: same),
                               from: g.coordinate(s), to: g.coordinate(t), slot: nil)
    }

    private static func noteLine(sunShortM: Double, sunShadyM: Double,
                                 sun: SolarPosition, same: Bool) -> String {
        var t = String(format: "太陽高度 %.1f°・方位 %.0f°", sun.altitudeDeg, sun.azimuthDeg)
        t += "・日なたを歩く距離 \(Int(sunShortM))m → \(Int(sunShadyM))m"
        if same { t += "（最短がそのまま日陰）" }
        return t
    }

}

extension Fmt {
    /// 「+3.0分」の 3.0 の部分。route.py は `round(x, 1)` なので小数1桁で出す。
    static func minutesOneDecimal(_ v: Double) -> String {
        String(format: "%.1f", v)
    }
}
