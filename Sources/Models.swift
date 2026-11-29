import Foundation
import CoreLocation

struct Spot: Identifiable {
    let name: String
    let coordinate: CLLocationCoordinate2D
    let note: String?
    var id: String { "\(name)-\(coordinate.latitude)-\(coordinate.longitude)" }
}

/// 散歩 API の LineString と landmarks を画面に渡す。
struct Course: Identifiable {
    let id = UUID()
    let mode: RegionalAPI.ExploreMode
    let coordinates: [CLLocationCoordinate2D]
    let spots: [Spot]
    let distanceM: Double?
    let durationS: Double?

    var name: String { mode == .loop ? "ぐるっと一周の散歩" : "片道の散歩" }

    init(route: RegionalAPI.WalkingRoute, mode: RegionalAPI.ExploreMode) throws {
        let points = route.coordinates
        guard route.mode == mode.rawValue, let first = points.first, let last = points.last, points.count >= 2 else {
            throw RegionalAPI.Failure.malformed("指定した形の散歩経路が返りませんでした")
        }
        self.mode = mode
        coordinates = points
        spots = [Spot(name: mode == .loop ? "スタート／ゴール" : "スタート", coordinate: first, note: nil)]
            + (route.landmarks ?? []).prefix(6).compactMap { landmark in
                guard let coordinate = landmark.coordinate2D, let name = landmark.name else { return nil }
                return Spot(name: name, coordinate: coordinate, note: landmark.category)
            }
            + (mode == .one_way ? [Spot(name: "ゴール", coordinate: last, note: nil)] : [])
        distanceM = route.properties?.distance_m
        durationS = route.properties?.estimated_duration_s
    }
}

struct ShadePoint {
    let lat: Double
    let lon: Double
    let shade: Bool?
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

enum Fmt {
    static func meters(_ meters: Double) -> String {
        if meters < 1000 { return meters.formatted(.number.precision(.fractionLength(0))) + "m" }
        return (meters / 1000).formatted(.number.precision(.fractionLength(1))) + "km"
    }

    static func percent(_ ratio: Double) -> String {
        ratio.formatted(.percent.precision(.fractionLength(0)))
    }
}
