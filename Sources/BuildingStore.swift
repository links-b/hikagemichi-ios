import Foundation
import CoreLocation
import MapKit
import os

/// PLATEAU LOD2 の建物 79,998 棟を、起動を止めずに持つための入れ物。
///
/// 16MB の JSON を `JSONDecoder` に通すと約 1.9 秒かかり、起動がその分遅れる。
/// そこで `tools/plateau_to_bin.py` で固定長のバイナリ（`buildings_plateau.hkmb`）に
/// 変換して同梱し、ここでは **memcpy 3回** で構造体の配列に載せ替えるだけにしている。
///
/// 影を作るときに 8 万棟を全部見ないよう、約 100m 四方のセルに建物を入れた
/// 空間索引（AWS Lambda 側 `app.py` の GRID と同じ考え方）を読み込み直後に組む。
/// 画面に映っている範囲のセルだけを引けば、見えている数百〜数千棟で済む。
final class BuildingStore {

    /// 建物のまとまり。構造体の配列ではなく「配列の構造体」で持つ（キャッシュに乗りやすい）。
    private(set) var count: Int = 0
    /// 高さ（m）
    private(set) var heights: [Float] = []
    /// `verts` への先頭 index。`starts[i]..<starts[i+1]` が i 番の輪郭
    private(set) var starts: [UInt32] = []
    /// 緯度経度 × 1e6 の整数。[lat, lon, lat, lon, ...]
    private(set) var verts: [Int32] = []
    /// 1棟ごとの bbox（minLat, minLon, maxLat, maxLon）
    private(set) var bboxes: [Float] = []

    private(set) var maxHeight: Double = 0
    private(set) var minLat = 0.0, minLon = 0.0, maxLat = 0.0, maxLon = 0.0

    /// 緯度経度 → MKMapPoint の係数。
    /// `MKMapPoint(coordinate)` は 1 点ごとに log/tan を踏むので、47万頂点だと効いてくる。
    /// 経度は厳密に線形。緯度はメルカトルで非線形だが、この bbox（約 2.9km）の中で
    /// 1次近似した誤差は実測 0.12m なので線形で持つ。
    private(set) var mapX0 = 0.0, mapDxDLon = 0.0
    private(set) var mapY0 = 0.0, mapDyDLat = 0.0, mapLat0 = 0.0

    /// 重複を弾くための世代印（Set より速い）
    private var stamp: [Int32] = []
    private var generation: Int32 = 0

    /// 空間索引
    private var cellCols = 0, cellRows = 0
    private var cellLatSpan = 0.0, cellLonSpan = 0.0
    /// セル c の中身は `cellItems[cellStart[c]..<cellStart[c+1]]`
    private var cellStart: [Int32] = []
    private var cellItems: [Int32] = []

    var isEmpty: Bool { count == 0 }

    // MARK: - 読み込み

    /// 同梱の `.hkmb` を読む。読めなければ `nil`。
    static func loadBundled(name: String = "buildings_plateau") -> BuildingStore? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "hkmb") else {
            Perf.log("BuildingStore: \(name).hkmb が見つかりません")
            return nil
        }
        return load(url: url)
    }

    static func load(url: URL) -> BuildingStore? {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let store = BuildingStore()
        guard store.parse(data) else { return nil }
        let t1 = CFAbsoluteTimeGetCurrent()
        store.buildGrid()
        let t2 = CFAbsoluteTimeGetCurrent()
        Perf.log(String(format: "BuildingStore: %d棟 読み込み %.1fms + 索引 %.1fms (%d cells)",
                        store.count, (t1 - t0) * 1000, (t2 - t1) * 1000, store.cellStart.count - 1))
        return store
    }

    private func parse(_ data: Data) -> Bool {
        // header: magic(4) version(4) count(4) vertexCount(4) + bbox(8*4) = 48 bytes
        guard data.count >= 48 else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            let magic = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            // "HKMB" を little-endian の UInt32 として見た値
            guard magic == 0x424D4B48 else { return false }
            let version = raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
            guard version == 1 else { return false }
            let n = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let nv = Int(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
            minLat = raw.loadUnaligned(fromByteOffset: 16, as: Double.self)
            minLon = raw.loadUnaligned(fromByteOffset: 24, as: Double.self)
            maxLat = raw.loadUnaligned(fromByteOffset: 32, as: Double.self)
            maxLon = raw.loadUnaligned(fromByteOffset: 40, as: Double.self)

            var off = 48
            let heightsBytes = n * 4
            let startsBytes = (n + 1) * 4
            let bboxBytes = n * 4 * 4
            let vertsBytes = nv * 2 * 4
            guard data.count >= off + heightsBytes + startsBytes + bboxBytes + vertsBytes else {
                return false
            }

            // memcpy で一気に載せる（1要素ずつ読むと 47万頂点で跳ねる）
            heights = Array(unsafeUninitializedCapacity: n) { buf, c in
                memcpy(buf.baseAddress!, base + off, heightsBytes); c = n
            }
            off += heightsBytes
            starts = Array(unsafeUninitializedCapacity: n + 1) { buf, c in
                memcpy(buf.baseAddress!, base + off, startsBytes); c = n + 1
            }
            off += startsBytes
            bboxes = Array(unsafeUninitializedCapacity: n * 4) { buf, c in
                memcpy(buf.baseAddress!, base + off, bboxBytes); c = n * 4
            }
            off += bboxBytes
            verts = Array(unsafeUninitializedCapacity: nv * 2) { buf, c in
                memcpy(buf.baseAddress!, base + off, vertsBytes); c = nv * 2
            }
            count = n
            maxHeight = Double(heights.max() ?? 0)
            stamp = [Int32](repeating: 0, count: n)

            mapLat0 = (minLat + maxLat) / 2
            let a = MKMapPoint(CLLocationCoordinate2D(latitude: mapLat0 - 0.001, longitude: 0))
            let b = MKMapPoint(CLLocationCoordinate2D(latitude: mapLat0 + 0.001, longitude: 0))
            mapY0 = (a.y + b.y) / 2
            mapDyDLat = (b.y - a.y) / 0.002
            let c = MKMapPoint(CLLocationCoordinate2D(latitude: mapLat0, longitude: 0))
            let d = MKMapPoint(CLLocationCoordinate2D(latitude: mapLat0, longitude: 1))
            mapX0 = c.x
            mapDxDLon = d.x - c.x
            return true
        }
    }

    // MARK: - 空間索引

    /// 約 100m 四方。lat 0.0009° ≒ 100m、lon 0.0011° ≒ 100m（北緯 35.7°）
    private func buildGrid() {
        guard count > 0, maxLat > minLat, maxLon > minLon else { return }
        cellLatSpan = 0.0009
        cellLonSpan = 0.0011
        cellCols = max(1, Int((maxLon - minLon) / cellLonSpan) + 1)
        cellRows = max(1, Int((maxLat - minLat) / cellLatSpan) + 1)
        let cells = cellCols * cellRows

        // 1棟が複数セルに跨るので、跨った分だけ全部に入れる（数え上げ→prefix sum→詰める）
        var counts = [Int32](repeating: 0, count: cells + 1)
        func forEachCell(_ i: Int, _ body: (Int) -> Void) {
            let b = i * 4
            let r0 = row(Double(bboxes[b])), r1 = row(Double(bboxes[b + 2]))
            let c0 = col(Double(bboxes[b + 1])), c1 = col(Double(bboxes[b + 3]))
            for r in r0...r1 { for c in c0...c1 { body(r * cellCols + c) } }
        }
        for i in 0..<count { forEachCell(i) { counts[$0 + 1] += 1 } }
        for c in 1...cells { counts[c] += counts[c - 1] }
        cellStart = counts
        var cursor = counts
        cellItems = [Int32](repeating: 0, count: Int(counts[cells]))
        for i in 0..<count {
            forEachCell(i) { cell in
                cellItems[Int(cursor[cell])] = Int32(i)
                cursor[cell] += 1
            }
        }
    }

    private func row(_ lat: Double) -> Int {
        min(cellRows - 1, max(0, Int((lat - minLat) / cellLatSpan)))
    }
    private func col(_ lon: Double) -> Int {
        min(cellCols - 1, max(0, Int((lon - minLon) / cellLonSpan)))
    }

    /// その地点のセルに入っている建物の index。範囲の外は nil。
    ///
    /// 以前は経路の日陰判定にも使っていたが、2026-11-29 に経路は API に寄せたので、
    /// いまは地図に描く影（と 3D）だけが使う。
    /// 影を1枚の画像に焼くより、点を直に判定する方が速くて、しかも
    /// サーバ（`app.py` の `in_shade`）と同じ答えになる（棟数を間引かないので）。
    func cell(lat: Double, lon: Double) -> ArraySlice<Int32>? {
        guard count > 0, !cellStart.isEmpty else { return nil }
        guard lat >= minLat, lat <= maxLat, lon >= minLon, lon <= maxLon else { return nil }
        let c = row(lat) * cellCols + col(lon)
        guard c >= 0, c + 1 < cellStart.count else { return nil }
        let s = Int(cellStart[c]), e = Int(cellStart[c + 1])
        guard s < e else { return nil }
        return cellItems[s..<e]
    }

    /// セルの番号（同じセルなら引き直さないための鍵）
    func cellIndex(lat: Double, lon: Double) -> Int {
        guard count > 0, !cellStart.isEmpty,
              lat >= minLat, lat <= maxLat, lon >= minLon, lon <= maxLon else { return -1 }
        return row(lat) * cellCols + col(lon)
    }

    /// 建物 i の輪郭に点が入っているか（`app.py` の `_point_in_poly` と同じ交差数判定）。
    /// 緯度経度は 1e-6 度の整数で持っているので、比較も整数のまま済ませる。
    func footprintContains(_ i: Int, latE6: Int32, lonE6: Int32) -> Bool {
        let s = Int(starts[i]), e = Int(starts[i + 1])
        let n = e - s
        guard n >= 3 else { return false }
        var inside = false
        var j = n - 1
        for k in 0..<n {
            let aLa = verts[(s + k) * 2], aLo = verts[(s + k) * 2 + 1]
            let bLa = verts[(s + j) * 2], bLo = verts[(s + j) * 2 + 1]
            if (aLo > lonE6) != (bLo > lonE6) {
                let t = Double(lonE6 - aLo) / Double(bLo - aLo)
                if Double(latE6) < Double(aLa) + t * Double(bLa - aLa) { inside = !inside }
            }
            j = k
        }
        return inside
    }

    /// 建物 i の bbox（minLat, minLon, maxLat, maxLon・度）
    func bbox(_ i: Int) -> (Float, Float, Float, Float) {
        let b = i * 4
        return (bboxes[b], bboxes[b + 1], bboxes[b + 2], bboxes[b + 3])
    }

    /// 画面に影を落とす建物の index を返す。
    ///
    /// 「画面の範囲を、いちばん高い建物の影の長さだけ広げて引く」だと、
    /// 高さ 333m の建物のために 500m 広げた範囲の 8m の建物まで全部拾ってしまう。
    /// そこで **1棟ごとに、その建物自身の影が画面に届くか** を見る。
    /// - Parameters:
    ///   - latPerHeight: 高さ1m あたり影が伸びる緯度（度・北向き成分）
    ///   - lonPerHeight: 同・経度（度・東向き成分）
    ///   - heightCap: 影の長さを 1200m で切るための高さの上限（m）
    func indices(visibleLat: ClosedRange<Double>, visibleLon: ClosedRange<Double>,
                 latPerHeight: Double, lonPerHeight: Double, heightCap: Double,
                 minHeight: Double, limit: Int) -> [Int32] {
        guard count > 0, !cellStart.isEmpty else { return [] }
        let effMax = min(maxHeight, heightCap)
        let latPad = abs(latPerHeight) * effMax
        let lonPad = abs(lonPerHeight) * effMax
        let qLat = (visibleLat.lowerBound - latPad)...(visibleLat.upperBound + latPad)
        let qLon = (visibleLon.lowerBound - lonPad)...(visibleLon.upperBound + lonPad)
        if qLat.upperBound < minLat || qLat.lowerBound > maxLat
            || qLon.upperBound < minLon || qLon.lowerBound > maxLon { return [] }

        let r0 = row(qLat.lowerBound), r1 = row(qLat.upperBound)
        let c0 = col(qLon.lowerBound), c1 = col(qLon.upperBound)
        let hMin = Float(minHeight)
        let vLo = Float(visibleLat.lowerBound), vHi = Float(visibleLat.upperBound)
        let wLo = Float(visibleLon.lowerBound), wHi = Float(visibleLon.upperBound)

        generation += 1
        let g = generation
        var out: [Int32] = []
        out.reserveCapacity(8192)
        for r in r0...r1 {
            for c in c0...c1 {
                let cell = r * cellCols + c
                let s = Int(cellStart[cell]), e = Int(cellStart[cell + 1])
                guard s < e else { continue }
                for k in s..<e {
                    let i = cellItems[k]
                    let ii = Int(i)
                    if stamp[ii] == g { continue }
                    stamp[ii] = g
                    let h = heights[ii]
                    if h < hMin { continue }
                    let b = ii * 4
                    // この建物の影が覆う範囲（底面 ∪ 影の先）
                    let hh = min(Double(h), heightCap)
                    let dLat = Float(hh * latPerHeight)
                    let dLon = Float(hh * lonPerHeight)
                    let loLat = min(bboxes[b], bboxes[b] + dLat)
                    let hiLat = max(bboxes[b + 2], bboxes[b + 2] + dLat)
                    let loLon = min(bboxes[b + 1], bboxes[b + 1] + dLon)
                    let hiLon = max(bboxes[b + 3], bboxes[b + 3] + dLon)
                    if hiLat < vLo || loLat > vHi { continue }
                    if hiLon < wLo || loLon > wHi { continue }
                    out.append(i)
                }
            }
        }
        if out.count > limit {
            out.sort { heights[Int($0)] > heights[Int($1)] }
            out.removeLast(out.count - limit)
        }
        return out
    }
}

/// 計測用のログ。`os_log` と標準出力の両方に出す（`log stream` でも `xcodebuild` でも拾える）。
enum Perf {
    static let logger = Logger(subsystem: "tech.gashin.hikagemichi", category: "perf")
    static func log(_ message: String) {
        logger.info("\(message, privacy: .public)")
        print("[perf] \(message)")
    }
    /// 所要時間を測って ms で出す
    @discardableResult
    static func measure<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let t0 = CFAbsoluteTimeGetCurrent()
        let v = try body()
        log(String(format: "%@ %.1fms", label, (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        return v
    }
}
