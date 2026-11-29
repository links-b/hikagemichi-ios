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

    func bounds(radiusMeters: Double) -> RegionalAPI.BBox {
        let northwest = TokyoMapProjection.unproject(east: east - radiusMeters, south: south - radiusMeters)
        let southeast = TokyoMapProjection.unproject(east: east + radiusMeters, south: south + radiusMeters)
        return RegionalAPI.BBox(west: northwest.longitude, south: southeast.latitude,
                               east: southeast.longitude, north: northwest.latitude)
    }
}
