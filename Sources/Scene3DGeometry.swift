import CoreLocation
import SceneKit

/// API と同じ投影を表示用のシーン中心に移す。
struct Scene3DFrame {
    private let east: Double
    private let south: Double

    init(center: CLLocationCoordinate2D) {
        (east, south) = TokyoMapProjection.project(center)
    }

    func placement(east: Double, south: Double) -> SCNVector3 {
        SCNVector3(Float(east - self.east), 0, Float(south - self.south))
    }

    func placement(_ coordinate: CLLocationCoordinate2D) -> SCNVector3 {
        let point = TokyoMapProjection.project(coordinate)
        return placement(east: point.east, south: point.south)
    }

    func bounds(for viewport: Scene3DViewport) -> RegionalAPI.BBox {
        let northwest = TokyoMapProjection.unproject(east: east + viewport.west, south: south + viewport.north)
        let southeast = TokyoMapProjection.unproject(east: east + viewport.east, south: south + viewport.south)
        return RegionalAPI.BBox(west: northwest.longitude, south: southeast.latitude,
                               east: southeast.longitude, north: northwest.latitude)
    }

    func coordinate(x: Double, z: Double) -> CLLocationCoordinate2D {
        TokyoMapProjection.unproject(east: east + x, south: south + z)
    }
}

/// Widen and align the frustum footprint so small camera movements reuse the catalog.
struct Scene3DViewport: Equatable {
    let west: Double
    let north: Double
    let east: Double
    let south: Double
    let focusX: Double
    let focusZ: Double

    @MainActor
    init?(view: SCNView) {
        let width = Float(view.bounds.width), height = Float(view.bounds.height)
        guard width > 0, height > 0, view.pointOfView != nil else { return nil }
        let corners = [
            SCNVector3(0, 0, 0), SCNVector3(width, 0, 0),
            SCNVector3(width, height, 0), SCNVector3(0, height, 0),
            SCNVector3(0, 0, 1), SCNVector3(width, 0, 1),
            SCNVector3(width, height, 1), SCNVector3(0, height, 1)
        ].map { view.unprojectPoint($0) }
        self.init(corners: corners)
    }

    init?(corners: [SCNVector3]) {
        guard corners.count == 8, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
            return nil
        }
        // Include the baked ground below zero and the Tokyo building skyline.
        let ground: Float = -1, skyline: Float = 700
        var points = corners.filter { (ground...skyline).contains($0.y) }
        let edges = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4),
                     (0, 4), (1, 5), (2, 6), (3, 7)]
        for (a, b) in edges {
            let start = corners[a], end = corners[b]
            guard start.y != end.y else { continue }
            for elevation in [ground, skyline] {
                let t = (elevation - start.y) / (end.y - start.y)
                if t > 0, t < 1 {
                    points.append(SCNVector3(start.x + t * (end.x - start.x), elevation,
                                             start.z + t * (end.z - start.z)))
                }
            }
        }
        guard let west = points.map({ Double($0.x) }).min(), let east = points.map({ Double($0.x) }).max(),
              let north = points.map({ Double($0.z) }).min(), let south = points.map({ Double($0.z) }).max() else {
            return nil
        }
        let margin = 80.0, grid = 250.0
        self.west = floor((west - margin) / grid) * grid
        self.north = floor((north - margin) / grid) * grid
        self.east = ceil((east + margin) / grid) * grid
        self.south = ceil((south + margin) / grid) * grid

        // The center of a perspective footprint is usually farther from the camera
        // than the point under the center of the screen. Load that point first.
        func midpoint(_ start: Int) -> SCNVector3 {
            let corners = corners[start..<(start + 4)]
            return SCNVector3(corners.reduce(0) { $0 + $1.x } / 4,
                              corners.reduce(0) { $0 + $1.y } / 4,
                              corners.reduce(0) { $0 + $1.z } / 4)
        }
        let start = midpoint(0), end = midpoint(4)
        let t = (ground - start.y) / (end.y - start.y)
        if t.isFinite, (0...1).contains(t) {
            self.focusX = Double(start.x + t * (end.x - start.x))
            self.focusZ = Double(start.z + t * (end.z - start.z))
        } else {
            self.focusX = (west + east) / 2
            self.focusZ = (north + south) / 2
        }
    }

    static func == (lhs: Scene3DViewport, rhs: Scene3DViewport) -> Bool {
        lhs.west == rhs.west && lhs.north == rhs.north && lhs.east == rhs.east && lhs.south == rhs.south
    }
}
