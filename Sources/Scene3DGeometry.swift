import Foundation
import SceneKit
import CoreLocation
import MapKit

/// Regional API の tokyo-local-mercator-v1 をシーン中心に平行移動する。
/// 同梱建物、USDZ タイル、歩行ルートの軸は +X 東・+Y 上・+Z 南。
struct Scene3DFrame {
    static let worldOrigin = [139.76713, 35.68124]  // [lon, lat]
    private static let radians = Double.pi / 180
    private static let radius = 6_378_137 * cos(worldOrigin[1] * radians)
    private static let originY = mercatorY(worldOrigin[1])
    private let centerEast: Double
    private let centerSouth: Double

    init(center: CLLocationCoordinate2D) {
        (centerEast, centerSouth) = Self.project(lat: center.latitude, lon: center.longitude)
    }

    /// 度 → メートル（x=東, z=南）
    func xz(lat: Double, lon: Double) -> (Float, Float) {
        let (east, south) = Self.project(lat: lat, lon: lon)
        return (Float(east - centerEast), Float(south - centerSouth))
    }

    func xz(_ c: CLLocationCoordinate2D) -> (Float, Float) { xz(lat: c.latitude, lon: c.longitude) }

    func placement(east: Double, south: Double) -> SCNVector3 {
        SCNVector3(Float(east - centerEast), 0, Float(south - centerSouth))
    }

    private static func project(lat: Double, lon: Double) -> (east: Double, south: Double) {
        (radius * radians * (lon - worldOrigin[0]), radius * (originY - mercatorY(lat)))
    }

    private static func mercatorY(_ latitude: Double) -> Double {
        asinh(tan(latitude * radians))
    }
}

/// PLATEAU のフットプリント（多角形）を高さぶん押し出して、3D の建物にする。
///
/// 作り方を2つ持っていて、**既定は `.mergedMesh`**。
/// iOS 26.1 シミュレータ（iPhone 16 Pro・計測専用に別に立てた機体）での実測:
///
/// | 棟数 | `.mergedMesh` 組み立て / 最初の絵 / スライダー / カメラ回転 | `.scnShape` 同 |
/// |---|---|---|
/// | 1,884 | 38ms / 242ms / 60fps / 60fps | — |
/// | 5,656（既定） | 120ms / 386ms / **58.3fps（最低 50）** / 60fps | — |
/// | 11,472 | 224ms / 420ms / 60fps / 60fps | 39ms / 352ms / **35.0fps（最低 29）** / 59.3fps |
/// | 38,140（半径2km） | 737ms / **1,003ms** / 60fps / 60fps | — |
///
/// スライダーの fps は 5:00→19:00 を 15 分刻みで**毎フレーム**動かした時の平均
/// （指で動かすよりずっと速い＝最悪の場合）。カメラは 360°を 2°/フレームで回した時。
/// **シミュレータは Mac の GPU で回るので実機の数字ではない。** 実機は未計測。
///
/// 影の付け方は `.deferred` と `.forward` を 5,656 棟で比べたが、
/// どちらも 60fps で差が出なかったので既定は `.deferred` のまま（`-forwardshadow` で切替）。
///
/// `.scnShape` は `SCNShape(path:extrusionDepth:)` に `UIBezierPath` を渡して
/// OS に三角形分割させる。凹んだ輪郭も正しく分かれるし組むのは速いが、
/// **1棟1ノード**なので描画の呼び出しが棟数ぶん出る。1万棟を超えると
/// 影の作り直しが入るスライダー操作で 36fps まで落ちた。
/// `flattenedClone()` で畳めば直りそうに見えるが、**畳めない**（下の注を参照）。
///
/// `.mergedMesh` は自分で三角形にして**全棟を1本の頂点配列**に詰める。
/// 壁は辺ごとの四角形なので分割が要らず、屋根だけ耳刈り（ear clipping）で分ける。
/// 描画は1回。3.8万棟でも 60fps のままで、効くのは組み立て時間（＝画面が開くまで）だけ。
/// **既定の 6,000 棟で 315ms で開いて 60fps** なので、そこを既定にした。
enum Scene3DGeometry {

    enum Mode: String {
        case mergedMesh
        case scnShape
    }

    struct Stats {
        var buildings = 0
        var vertices = 0
        var triangles = 0
        /// ジオメトリを組むのにかかった時間（ms）
        var buildMs = 0.0
        var mode: Mode = .mergedMesh
    }

    // MARK: - 入口

    /// 建物のノードと、組むのにかかった実測値を返す。
    static func buildingsNode(store: BuildingStore, indices: [Int32], frame: Scene3DFrame,
                              mode: Mode = .mergedMesh) -> (SCNNode, Stats) {
        let t0 = CFAbsoluteTimeGetCurrent()
        var stats = Stats()
        stats.mode = mode
        let node: SCNNode
        switch mode {
        case .mergedMesh: (node, stats) = merged(store: store, indices: indices, frame: frame, stats: &stats)
        case .scnShape:   (node, stats) = shapes(store: store, indices: indices, frame: frame, stats: &stats)
        }
        stats.buildMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        Perf.log(String(format: "Scene3D: %@ %d棟 → 頂点%d 三角%d %.1fms",
                        mode.rawValue, stats.buildings, stats.vertices, stats.triangles, stats.buildMs))
        return (node, stats)
    }

    // MARK: - 全棟を1つのジオメトリに詰める

    private static func merged(store: BuildingStore, indices: [Int32], frame: Scene3DFrame,
                               stats: inout Stats) -> (SCNNode, Stats) {
        var positions: [Float] = []
        var normals: [Float] = []
        var idx: [UInt32] = []
        positions.reserveCapacity(indices.count * 8 * 3 * 4)
        normals.reserveCapacity(indices.count * 8 * 3 * 4)
        idx.reserveCapacity(indices.count * 8 * 6)

        // 耳刈りの作業用（毎棟で使い回す。確保しなおすと棟数ぶん効く）
        var u: [Float] = [], v: [Float] = []
        var tri: [Int] = []

        for bi in indices {
            let i = Int(bi)
            let s = Int(store.starts[i]), e = Int(store.starts[i + 1])
            let n = e - s
            guard n >= 3 else { continue }
            let h = store.heights[i]
            guard h > 0 else { continue }

            // 輪郭を (u=東, v=北) のメートルに。耳刈りは反時計回りを前提にする
            u.removeAll(keepingCapacity: true)
            v.removeAll(keepingCapacity: true)
            for k in s..<e {
                let lat = Double(store.verts[k * 2]) / 1e6
                let lon = Double(store.verts[k * 2 + 1]) / 1e6
                let (x, z) = frame.xz(lat: lat, lon: lon)
                u.append(x)
                v.append(-z)   // 北向きを正に
            }
            // 符号付き面積で向きをそろえる（PLATEAU の輪郭は時計回りも混ざっている）
            var area: Float = 0
            for k in 0..<n {
                let k2 = (k + 1) % n
                area += u[k] * v[k2] - u[k2] * v[k]
            }
            if area < 0 { u.reverse(); v.reverse() }
            // つぶれた輪郭（面積ほぼ0）は飛ばす。耳刈りが回らない
            guard abs(area) > 0.5 else { continue }

            let base = UInt32(positions.count / 3)

            // --- 壁 ---
            // 反時計回りなので「進行方向の右」が外側。法線 = 辺の向き × 上
            for k in 0..<n {
                let k2 = (k + 1) % n
                let x0 = u[k], z0 = -v[k]
                let x1 = u[k2], z1 = -v[k2]
                let du = u[k2] - u[k], dv = v[k2] - v[k]
                let len = (du * du + dv * dv).squareRoot()
                guard len > 0.01 else { continue }
                let nx = dv / len, nz = du / len   // 外向き
                let o = UInt32(positions.count / 3)
                // 下2点 → 上2点
                positions.append(contentsOf: [x0, 0, z0, x1, 0, z1, x1, h, z1, x0, h, z0])
                for _ in 0..<4 { normals.append(contentsOf: [nx, 0, nz]) }
                idx.append(contentsOf: [o, o + 1, o + 2, o, o + 2, o + 3])
            }

            // --- 屋根 ---
            tri.removeAll(keepingCapacity: true)
            earClip(u: u, v: v, into: &tri)
            if !tri.isEmpty {
                let roofBase = UInt32(positions.count / 3)
                for k in 0..<n {
                    positions.append(contentsOf: [u[k], h, -v[k]])
                    normals.append(contentsOf: [0, 1, 0])
                }
                for t in tri { idx.append(roofBase + UInt32(t)) }
            }
            _ = base
            stats.buildings += 1
        }

        stats.vertices = positions.count / 3
        stats.triangles = idx.count / 3
        let node = SCNNode()
        guard !idx.isEmpty else { return (node, stats) }

        let posSource = SCNGeometrySource(data: Data(bytes: positions, count: positions.count * 4),
                                          semantic: .vertex, vectorCount: positions.count / 3,
                                          usesFloatComponents: true, componentsPerVector: 3,
                                          bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let nrmSource = SCNGeometrySource(data: Data(bytes: normals, count: normals.count * 4),
                                          semantic: .normal, vectorCount: normals.count / 3,
                                          usesFloatComponents: true, componentsPerVector: 3,
                                          bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let element = SCNGeometryElement(data: Data(bytes: idx, count: idx.count * 4),
                                         primitiveType: .triangles,
                                         primitiveCount: idx.count / 3, bytesPerIndex: 4)
        let geo = SCNGeometry(sources: [posSource, nrmSource], elements: [element])
        geo.materials = [buildingMaterial()]
        node.geometry = geo
        node.name = "buildings"
        node.castsShadow = true
        return (node, stats)
    }

    /// 単純多角形（穴なし・反時計回り）の耳刈り。`into` に輪郭の index で三角形を詰める。
    ///
    /// `SCNShape` に任せる手もあるが、そちらは1棟1ノードになる（`Mode` の解説を参照）。
    private static func earClip(u: [Float], v: [Float], into out: inout [Int]) {
        let n = u.count
        guard n >= 3 else { return }
        if n == 3 { out.append(contentsOf: [0, 1, 2]); return }
        var poly = Array(0..<n)
        var guardCount = 0
        let maxLoops = n * n + 16

        @inline(__always) func cross(_ a: Int, _ b: Int, _ c: Int) -> Float {
            (u[b] - u[a]) * (v[c] - v[a]) - (v[b] - v[a]) * (u[c] - u[a])
        }
        @inline(__always) func inside(_ a: Int, _ b: Int, _ c: Int, _ p: Int) -> Bool {
            // p が三角形 abc の中（反時計回りを前提）
            cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
        }

        while poly.count > 3 {
            guardCount += 1
            if guardCount > maxLoops { break }   // 自己交差のある輪郭で無限に回らないよう
            var cut = false
            for k in 0..<poly.count {
                let ia = poly[(k + poly.count - 1) % poly.count]
                let ib = poly[k]
                let ic = poly[(k + 1) % poly.count]
                guard cross(ia, ib, ic) > 0 else { continue }   // 凸の角だけが耳になれる
                var ok = true
                for p in poly where p != ia && p != ib && p != ic {
                    if inside(ia, ib, ic, p) { ok = false; break }
                }
                guard ok else { continue }
                out.append(contentsOf: [ia, ib, ic])
                poly.remove(at: k)
                cut = true
                break
            }
            if !cut { break }   // どの角も耳にならない（自己交差）。残りは扇で済ませる
        }
        if poly.count == 3 {
            out.append(contentsOf: [poly[0], poly[1], poly[2]])
        } else if poly.count > 3 {
            for k in 1..<(poly.count - 1) {
                out.append(contentsOf: [poly[0], poly[k], poly[k + 1]])
            }
        }
    }

    // MARK: - SCNShape に OS の三角形分割をさせる（比較用）

    private static func shapes(store: BuildingStore, indices: [Int32], frame: Scene3DFrame,
                              stats: inout Stats) -> (SCNNode, Stats) {
        let container = SCNNode()
        container.name = "buildings-shape"
        let material = buildingMaterial()
        for bi in indices {
            let i = Int(bi)
            let s = Int(store.starts[i]), e = Int(store.starts[i + 1])
            guard e - s >= 3 else { continue }
            let h = CGFloat(store.heights[i])
            guard h > 0 else { continue }
            let path = UIBezierPath()
            for k in s..<e {
                let lat = Double(store.verts[k * 2]) / 1e6
                let lon = Double(store.verts[k * 2 + 1]) / 1e6
                let (x, z) = frame.xz(lat: lat, lon: lon)
                // SCNShape は XY 平面の path を Z 方向に押し出す。
                // あとで X 軸まわりに -90° 回して立てるので、ここでは y に「北」を入れる
                let p = CGPoint(x: CGFloat(x), y: CGFloat(-z))
                if k == s { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.close()
            let shape = SCNShape(path: path, extrusionDepth: h)
            shape.chamferRadius = 0
            shape.materials = [material]
            let node = SCNNode(geometry: shape)
            // 押し出しは中心が原点なので、半分だけ持ち上げてから立てる
            node.eulerAngles.x = -.pi / 2
            node.position = SCNVector3(0, Float(h) / 2, 0)
            node.castsShadow = true
            container.addChildNode(node)
            stats.buildings += 1
        }
        // **`flattenedClone()` は使えない。** ノードが数千個あるので1つに畳みたいが、
        // `SCNShape` は実際に描かれるまで三角形を作らない（遅延）ので、畳んだ時点では
        // 中身が空で、**平たいフットプリントだけが地面に貼られた絵**になった（実測・2026-11-29）。
        // なので1棟1ノードのまま返す。描画の呼び出しが棟数ぶん出るのがこの作りの弱点。
        container.castsShadow = true
        return (container, stats)
    }

    // MARK: - 見た目

    /// 建物。Theme どおり無彩色（彩度のある色はルートと現在地だけ）。
    static func buildingMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(white: 0.86, alpha: 1)
        m.roughness.contents = 0.9
        m.metalness.contents = 0.0
        m.isDoubleSided = false
        return m
    }

    static func groundMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(white: 0.97, alpha: 1)
        m.roughness.contents = 1.0
        m.metalness.contents = 0.0
        return m
    }
}
