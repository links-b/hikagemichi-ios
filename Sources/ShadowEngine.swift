import Foundation
import CoreGraphics
import MapKit

/// 建物の底面を、太陽の反対側へ「高さ ÷ tan(太陽高度)」だけ押し出して影の輪郭を作る。
/// 色は付けない（グレーの濃淡だけ）。
///
/// PLATEAU 79,998 棟になったので、作りは 2026-11-29 に2つ変えた:
///  1. **空間索引**（`BuildingStore.indices`）で、画面に映っている範囲＋影の長さの分だけ引く。
///  2. **影を 1 枚の白黒画像にまとめる**。`MKPolygon` を数千個ぶら下げると
///     `MKPolygonRenderer` が同じ数だけ作られて時刻スライダーが完全に固まる
///     （実測: 79,998 枚の overlay を足すと 115 秒経っても入れ替わらない）。
///     次に 1 枚の `CGPath` にまとめたが、こんどは **1 タイル描くのに 0.8〜2.2 秒**
///     かかった（9,000 サブパスのエッジ表を毎タイル作り直すため）。
///     最後に、影を自前で白黒に焼いて 1 枚の画像として塗る形にした。
///     重なった影が二重に濃くならないのも、この形なら自然に効く。
enum ShadowEngine {

    /// 影ひとまとまり。
    struct Field {
        /// 影を焼いた白黒。**描くのも数えるのもこれ 1 枚**。
        let mask: ShadeMask?
        /// `mask` が覆っている範囲
        let mapRect: MKMapRect
        let sun: SolarPosition
        let buildingCount: Int
        /// 入れ替えるべきかを見る指紋
        let signature: String

        static func empty(sun: SolarPosition, signature: String) -> Field {
            Field(mask: nil, mapRect: .null, sun: sun, buildingCount: 0, signature: signature)
        }
        var isEmpty: Bool { mask == nil }
    }

    /// 影の占有を 1 バイト／ピクセルで持つ白黒。
    ///
    /// はじめは `CGPath.contains` を点ごとに呼び、次に `CGContext.fillPath` で
    /// 一括に焼こうとしたが、**どちらも影 9,000 枚では使えなかった**
    /// （contains はコース1本 104ms、fillPath は 9,000 サブパスのエッジ表を
    /// 作り直すのでスライダー1段が 0.5 秒以上）。
    /// CoreGraphics を通さず、1 棟ずつ自分の凸多角形だけを塗る（触るのは数十ピクセル）。
    ///
    /// 値は **影＝0 / 日なた＝255**。`CGContext.clip(to:mask:)` のグレースケールは
    /// 「1 が遮る・0 が塗る」の逆アルファなので、そのまま clip に渡せる向きにしてある。
    /// 解像度は画面の幅いっぱいで最大 1400px（iPhone の実ピクセルと同じくらい）なので、
    /// 画いた時にブロックに見えない。
    struct ShadeMask {
        fileprivate(set) var bits: [UInt8]
        let width: Int, height: Int
        /// map point → ピクセル
        let originX: Double, originY: Double, scale: Double

        /// その地点が日陰か。枠の外なら `nil`（分からないので数に入れない）。
        func shaded(at p: MKMapPoint) -> Bool? {
            let x = Int((p.x - originX) * scale)
            let y = Int((p.y - originY) * scale)
            guard x >= 0, x < width, y >= 0, y < height else { return nil }
            return bits[y * width + x] == 0
        }

        /// 塗りを切り抜くための画像。`CGContext.clip(to:mask:)` に渡す。
        func makeClipMask() -> CGImage? {
            guard let provider = CGDataProvider(data: Data(bits) as CFData) else { return nil }
            return CGImage(width: width, height: height,
                           bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                           space: CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: provider, decode: nil,
                           shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    /// 画面に映っている範囲の影を作る。
    /// - Parameters:
    ///   - visible: いま地図に映っている範囲。これより外の建物は、影がここに届く分だけ見る。
    ///   - minHeightOverride: 低い建物を落とす閾値を自分で決める（経路検索は 0＝全部見る）
    ///   - limit: 見る棟数の上限（多い時は高い順に残る）
    ///   - metersPerPixel: 影を焼く粗さ。描画は 0.4m/px まで細かく、経路検索は粗くて速い方がよい
    static func field(store: BuildingStore, visible: MKMapRect, date: Date,
                      latitude: Double, longitude: Double,
                      minHeightOverride: Double? = nil, limit: Int = 9000,
                      metersPerPixel: Double? = nil) -> Field {
        let sun = SolarPosition.at(date: date, latitude: latitude, longitude: longitude)
        let sig0 = signature(visible: visible, date: date)
        // 太陽が地平線の下、または低すぎる（影が長すぎて意味がない）ときは空
        guard sun.altitudeDeg > 3, !store.isEmpty else {
            return .empty(sun: sun, signature: sig0 + "/none")
        }

        // 少し指で動かしても影が切れないよう、画面より 20% 広く作る
        let vis = visible.insetBy(dx: -visible.width * 0.1, dy: -visible.height * 0.1)
        let tanAlt = tan(sun.altitudeDeg * .pi / 180)
        // 影が伸びる方向＝太陽の方位の反対
        let dirRad = (sun.azimuthDeg + 180) * .pi / 180
        let mPerLat = 111_320.0
        let mPerLon = 111_320.0 * cos(latitude * .pi / 180)
        // 高さ 1m あたり影が伸びる度数。影の長さは 1200m で切る（日の出直後の無限長）
        let latPerHeight = cos(dirRad) / tanAlt / mPerLat
        let lonPerHeight = sin(dirRad) / tanAlt / mPerLon
        let heightCap = 1200 * tanAlt

        // 画面の範囲（度）
        let nw = MKMapPoint(x: vis.minX, y: vis.minY).coordinate
        let se = MKMapPoint(x: vis.maxX, y: vis.maxY).coordinate
        let visLat = min(nw.latitude, se.latitude)...max(nw.latitude, se.latitude)
        let visLon = min(nw.longitude, se.longitude)...max(nw.longitude, se.longitude)

        // 引きの広さで、小さい建物を落とす。遠くまで見ている時に 5m の物置の影は 1px も無い。
        let spanMeters = (visLat.upperBound - visLat.lowerBound) * mPerLat
        let minHeight: Double
        switch spanMeters {
        case ..<900:   minHeight = 0
        case ..<1800:  minHeight = 8
        case ..<3600:  minHeight = 15
        default:       minHeight = 30
        }

        let idx = store.indices(visibleLat: visLat, visibleLon: visLon,
                                latPerHeight: latPerHeight, lonPerHeight: lonPerHeight,
                                heightCap: heightCap, minHeight: minHeightOverride ?? minHeight,
                                limit: limit)
        guard !idx.isEmpty else { return .empty(sun: sun, signature: sig0 + "/0") }

        // 緯度経度 → MKMapPoint は 1 次式で済ませる（`MKMapPoint(coordinate)` は
        // 1 点ごとに log/tan を踏む。47万頂点のうち見える分でも効く。誤差は実測 0.12m）
        let x0 = store.mapX0, dxdLon = store.mapDxDLon
        let y0 = store.mapY0, dydLat = store.mapDyDLat, lat0 = store.mapLat0

        var hull = [CGPoint](repeating: .zero, count: 320)
        var pts = [CGPoint](repeating: .zero, count: 320)

        // 影を焼く白黒。画面の幅を 1400px で割る（＝だいたい実機のピクセル）。
        // いちばん寄った時でも細かすぎず、引いた時でもブロックに見えない。
        let perMeter = MKMapPointsPerMeterAtLatitude(35.66)
        var maskScale = 1400 / max(vis.width, vis.height)
        if let mpp = metersPerPixel {
            maskScale = 1.0 / (mpp * perMeter)                 // 粗さを指定された時はそれに合わせる
        } else {
            maskScale = min(maskScale, 1.0 / (0.4 * perMeter)) // 0.4m/px より細かくはしない
        }
        let mw = max(1, Int((vis.width * maskScale).rounded(.up)))
        let mh = max(1, Int((vis.height * maskScale).rounded(.up)))
        var mask = ShadeMask(bits: [UInt8](repeating: 255, count: mw * mh),
                             width: mw, height: mh,
                             originX: vis.minX, originY: vis.minY, scale: maskScale)

        store.heights.withUnsafeBufferPointer { H in
        store.starts.withUnsafeBufferPointer { S in
        store.verts.withUnsafeBufferPointer { V in
            for i in idx {
                let bi = Int(i)
                let s = Int(S[bi]), e = Int(S[bi + 1])
                let n = e - s
                guard n >= 3 else { continue }
                let hh = min(Double(H[bi]), heightCap)
                let dxm = hh * lonPerHeight * dxdLon
                let dym = hh * latPerHeight * dydLat

                let need = n * 2
                if pts.count < need { pts = [CGPoint](repeating: .zero, count: need) }
                if hull.count < need + 4 { hull = [CGPoint](repeating: .zero, count: need + 4) }

                for k in 0..<n {
                    let la = Double(V[(s + k) * 2]) * 1e-6
                    let lo = Double(V[(s + k) * 2 + 1]) * 1e-6
                    let px = x0 + lo * dxdLon
                    let py = y0 + (la - lat0) * dydLat
                    pts[k * 2] = CGPoint(x: px, y: py)
                    pts[k * 2 + 1] = CGPoint(x: px + dxm, y: py + dym)
                }

                let m = convexHull(&pts, count: need, into: &hull)
                guard m >= 3 else { continue }
                fillConvex(hull, count: m, into: &mask)
            }
        }}}

        return Field(mask: mask, mapRect: vis, sun: sun, buildingCount: idx.count,
                     signature: sig0 + "/\(idx.count)")
    }

    /// 同じ引きと同じ時刻なら作り直さない。地図を少し動かしただけで組み直すと指が重くなる。
    /// 範囲は 150m、時刻は 15 分の粒度でまとめる。
    private static func signature(visible: MKMapRect, date: Date) -> String {
        let q = 150.0 * MKMapPointsPerMeterAtLatitude(35.66)
        let x = (visible.midX / q).rounded(), y = (visible.midY / q).rounded()
        let w = (visible.width / q).rounded()
        let t = (date.timeIntervalSince1970 / 900).rounded()
        return "\(Int(x))_\(Int(y))_\(Int(w))_\(Int(t))"
    }

    /// コース1本の、その時刻の日陰率。コースの線を一定間隔で刻んで、影の中の割合を出す。
    ///
    /// 画面に映っていない区間は数に入れない（影をそこまで作っていないので、
    /// 「日向」と数えると嘘になる）。コースを選ぶと地図はコース全体が入るよう合わせるので、
    /// ふだんは全区間が入る。
    static func shadeRatio(course: Course, field: Field, stepMeters: Double = 15) -> Double? {
        guard let mask = field.mask else { return nil }
        let coords = course.coordinates
        guard coords.count >= 2 else { return nil }
        var total = 0, shaded = 0
        for i in 0..<(coords.count - 1) {
            let a = coords[i], b = coords[i + 1]
            let d = CourseRepository.meters(a.latitude, a.longitude, b.latitude, b.longitude)
            let n = max(1, Int(d / stepMeters))
            for k in 0..<n {
                let t = Double(k) / Double(n)
                let mp = MKMapPoint(CLLocationCoordinate2D(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t))
                guard let hit = mask.shaded(at: mp) else { continue }
                total += 1
                if hit { shaded += 1 }
            }
        }
        // 半分も画面に入っていない時は数字にしない
        guard total >= 8 else { return nil }
        return Double(shaded) / Double(total)
    }

    /// 凸多角形（map point 空間）を白黒に塗る。走査線ごとに全辺と交わるだけの素直な実装。
    /// 1 棟ぶんは数十ピクセルなので、これで 8 万棟でも持つ。
    private static func fillConvex(_ poly: [CGPoint], count n: Int, into mask: inout ShadeMask) {
        guard n >= 3 else { return }
        let ox = mask.originX, oy = mask.originY, sc = mask.scale
        let w = mask.width, h = mask.height

        // 先にピクセル座標に直す（走査線ごとに掛け直さない）
        var px = [Double](repeating: 0, count: n)
        var py = [Double](repeating: 0, count: n)
        var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
        for k in 0..<n {
            px[k] = (Double(poly[k].x) - ox) * sc
            py[k] = (Double(poly[k].y) - oy) * sc
            minY = min(minY, py[k]); maxY = max(maxY, py[k])
        }
        var y0 = Int(minY.rounded(.down)), y1 = Int(maxY.rounded(.up))
        if y1 < 0 || y0 >= h { return }
        y0 = max(0, y0); y1 = min(h - 1, y1)

        mask.bits.withUnsafeMutableBufferPointer { bits in
            for yi in y0...y1 {
                let yc = Double(yi) + 0.5
                var xlo = Double.greatestFiniteMagnitude
                var xhi = -Double.greatestFiniteMagnitude
                var a = n - 1
                for b in 0..<n {
                    let ya = py[a], yb = py[b]
                    if (ya > yc) != (yb > yc) {
                        let x = px[a] + (px[b] - px[a]) * (yc - ya) / (yb - ya)
                        xlo = min(xlo, x); xhi = max(xhi, x)
                    }
                    a = b
                }
                guard xhi >= xlo else { continue }
                var x0 = Int(xlo.rounded(.down)), x1 = Int(xhi.rounded(.up))
                if x1 < 0 || x0 >= w { continue }
                x0 = max(0, x0); x1 = min(w - 1, x1)
                let base = yi * w
                for x in x0...x1 { bits[base + x] = 0 }
            }
        }
    }

    // MARK: - 幾何

    /// Andrew's monotone chain。確保済みのバッファを使い回す（毎棟で配列を作らない）。
    /// 戻り値は `out` に書いた点数。
    private static func convexHull(_ input: inout [CGPoint], count n: Int,
                                   into out: inout [CGPoint]) -> Int {
        guard n >= 3 else { return 0 }
        input[0..<n].sort { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var k = 0
        for i in 0..<n {
            let p = input[i]
            while k >= 2 && cross(out[k - 2], out[k - 1], p) <= 0 { k -= 1 }
            out[k] = p; k += 1
        }
        let lower = k + 1
        for i in stride(from: n - 2, through: 0, by: -1) {
            let p = input[i]
            while k >= lower && cross(out[k - 2], out[k - 1], p) <= 0 { k -= 1 }
            out[k] = p; k += 1
        }
        return max(0, k - 1)   // 最後の点は始点と同じなので落とす
    }
}
