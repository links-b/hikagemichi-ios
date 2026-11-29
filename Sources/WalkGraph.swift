import Foundation
import CoreLocation

/// 歩行者ネットワーク（OpenStreetMap・ODbL）。同梱バイナリ `walkgraph.hkmg` から読む。
///
/// 作り方は `tools/walkgraph_to_bin.py`（JSON のままだと起動に数百ミリ秒乗る）。
/// 隣接は CSR（`adjStart` / `adjNode` / `adjLen` / `adjEdge`）で持つ。
/// 配列の配列にすると 33,311 本の `[Int]` が別々に確保されて、読み込みだけで数十ms 増える。
final class WalkGraph {
    static let shared = WalkGraph()

    /// 1e-6 度の整数で持つ（float32 の度だと 1m 強ずれて隣の道に乗る）
    private(set) var latE6: [Int32] = []
    private(set) var lonE6: [Int32] = []
    private(set) var edgeU: [UInt32] = []
    private(set) var edgeV: [UInt32] = []
    private(set) var edgeLen: [Float] = []

    private(set) var adjStart: [Int32] = []
    private(set) var adjNode: [Int32] = []
    private(set) var adjEdge: [Int32] = []
    private(set) var adjLen: [Float] = []

    /// ノードを引くための粗い格子（route.py と同じ 0.001 度 ≒ 110m 四方）
    private static let cellDeg = 0.001
    private var grid: [Int64: [Int32]] = [:]

    private(set) var source = "OpenStreetMap contributors (ODbL)"
    private(set) var loadMs: Double = 0
    private(set) var adjMs: Double = 0
    private(set) var gridMs: Double = 0
    private var loaded = false
    private let lock = NSLock()

    var nodeCount: Int { latE6.count }
    var edgeCount: Int { edgeLen.count }
    var isEmpty: Bool { latE6.isEmpty }

    func coordinate(_ n: Int) -> CLLocationCoordinate2D {
        .init(latitude: Double(latE6[n]) * 1e-6, longitude: Double(lonE6[n]) * 1e-6)
    }

    // MARK: - 読み込み

    /// **main では呼ばない**（実測は README）。経路を引く側（背景）から最初に触られた時に読む。
    func loadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let url = Bundle.main.url(forResource: "walkgraph", withExtension: "hkmg"),
              let data = try? Data(contentsOf: url), data.count > 32 else {
            print("[WalkGraph] walkgraph.hkmg が読めません（端末だけの経路検索はできません）")
            return
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func u32(_ off: Int) -> UInt32 { raw.loadUnaligned(fromByteOffset: off, as: UInt32.self) }
            func f64(_ off: Int) -> Double { raw.loadUnaligned(fromByteOffset: off, as: Double.self) }
            guard raw.count > 24,
                  raw[0] == UInt8(ascii: "H"), raw[1] == UInt8(ascii: "K"),
                  raw[2] == UInt8(ascii: "M"), raw[3] == UInt8(ascii: "G"),
                  u32(4) == 1 else {
                print("[WalkGraph] 形が違います（magic か version）")
                return
            }
            let nodeCount = Int(u32(8)), edgeCountRaw = Int(u32(12))
            var off = 16 + 32          // bbox（f64×4）は読み飛ばす
            _ = f64(16)
            let srcLen = Int(u32(off)); off += 4
            if srcLen > 0, srcLen < 512, off + srcLen <= raw.count {
                let bytes = Array(UnsafeRawBufferPointer(rebasing: raw[off..<(off + srcLen)]))
                source = String(decoding: bytes, as: UTF8.self)
            }
            off += srcLen

            guard off + nodeCount * 8 + edgeCountRaw * 12 <= raw.count else {
                print("[WalkGraph] 長さが足りません")
                return
            }
            latE6 = [Int32](repeating: 0, count: nodeCount)
            lonE6 = [Int32](repeating: 0, count: nodeCount)
            for i in 0..<nodeCount {
                let p = off + i * 8
                latE6[i] = raw.loadUnaligned(fromByteOffset: p, as: Int32.self)
                lonE6[i] = raw.loadUnaligned(fromByteOffset: p + 4, as: Int32.self)
            }
            off += nodeCount * 8

            edgeU = [UInt32](repeating: 0, count: edgeCountRaw)
            edgeV = [UInt32](repeating: 0, count: edgeCountRaw)
            edgeLen = [Float](repeating: 0, count: edgeCountRaw)
            for i in 0..<edgeCountRaw {
                let p = off + i * 12
                edgeU[i] = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                edgeV[i] = raw.loadUnaligned(fromByteOffset: p + 4, as: UInt32.self)
                edgeLen[i] = raw.loadUnaligned(fromByteOffset: p + 8, as: Float.self)
            }
        }
        loadMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        guard !latE6.isEmpty else { return }

        // CSR の隣接（両方向）
        let t1 = CFAbsoluteTimeGetCurrent()
        let n = latE6.count
        var degree = [Int32](repeating: 0, count: n)
        for i in 0..<edgeLen.count {
            degree[Int(edgeU[i])] += 1
            degree[Int(edgeV[i])] += 1
        }
        adjStart = [Int32](repeating: 0, count: n + 1)
        for i in 0..<n { adjStart[i + 1] = adjStart[i] + degree[i] }
        let total = Int(adjStart[n])
        adjNode = [Int32](repeating: 0, count: total)
        adjEdge = [Int32](repeating: 0, count: total)
        adjLen = [Float](repeating: 0, count: total)
        var cursor = adjStart
        for i in 0..<edgeLen.count {
            let u = Int(edgeU[i]), v = Int(edgeV[i]), w = edgeLen[i]
            var p = Int(cursor[u]); adjNode[p] = Int32(v); adjEdge[p] = Int32(i); adjLen[p] = w
            cursor[u] = Int32(p + 1)
            p = Int(cursor[v]); adjNode[p] = Int32(u); adjEdge[p] = Int32(i); adjLen[p] = w
            cursor[v] = Int32(p + 1)
        }
        adjMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000

        let t2 = CFAbsoluteTimeGetCurrent()
        grid = [:]
        grid.reserveCapacity(n / 4)
        for i in 0..<n {
            grid[Self.key(lat: Double(latE6[i]) * 1e-6, lon: Double(lonE6[i]) * 1e-6), default: []]
                .append(Int32(i))
        }
        gridMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000

        Perf.log(String(format: "歩行グラフ %dノード/%dエッジ 読み込み %.1fms + 隣接 %.1fms + 格子 %.1fms",
                        n, edgeLen.count, loadMs, adjMs, gridMs))
    }

    private static func key(lat: Double, lon: Double) -> Int64 {
        let i = Int64(floor(lat / cellDeg)), j = Int64(floor(lon / cellDeg))
        return i << 24 | (j & 0xFF_FFFF)
    }

    // MARK: - 距離とノード検索

    static let mPerDegLat = 111_320.0
    static func mPerDegLon(_ lat: Double) -> Double { 111_320.0 * cos(lat * .pi / 180) }

    static func meters(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let dx = (bLon - aLon) * mPerDegLon(aLat)
        let dy = (bLat - aLat) * mPerDegLat
        return (dx * dx + dy * dy).squareRoot()
    }

    func meters(from n: Int, to m: Int) -> Double {
        Self.meters(Double(latE6[n]) * 1e-6, Double(lonE6[n]) * 1e-6,
                    Double(latE6[m]) * 1e-6, Double(lonE6[m]) * 1e-6)
    }

    /// いちばん近いノード。見つかるまで輪を広げる（route.py の `nearest_node` と同じ）。
    func nearestNode(lat: Double, lon: Double) -> Int? {
        loadIfNeeded()
        guard !latE6.isEmpty else { return nil }
        let ci = Int(floor(lat / Self.cellDeg)), cj = Int(floor(lon / Self.cellDeg))
        for r in 1..<40 {
            var best = -1
            var bestD = Double.greatestFiniteMagnitude
            for i in (ci - r)...(ci + r) {
                for j in (cj - r)...(cj + r) {
                    guard let list = grid[Int64(i) << 24 | (Int64(j) & 0xFF_FFFF)] else { continue }
                    for idx in list {
                        let n = Int(idx)
                        let d = Self.meters(lat, lon, Double(latE6[n]) * 1e-6, Double(lonE6[n]) * 1e-6)
                        if d < bestD { bestD = d; best = n }
                    }
                }
            }
            if best >= 0 { return best }
        }
        return nil
    }
}
