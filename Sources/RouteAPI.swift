import CoreLocation
import Foundation

/// Regional API で最短経路と日射を抑えた経路を比較する。
enum RouteAPI {
    struct Leg {
        let minutes: Double
        let shade_ratio: Double?
        let coordinates: [CLLocationCoordinate2D]
        let shade_points: [ShadePoint]?

        init(route: RegionalAPI.WalkingRoute, shadeRatio: Double?, shadePoints: [ShadePoint]? = nil) throws {
            guard route.coordinates.count >= 2,
                  let seconds = route.properties?.estimated_duration_s, seconds.isFinite, seconds >= 0 else {
                throw RegionalAPI.Failure.transport("経路が返りませんでした")
            }
            minutes = seconds / 60
            shade_ratio = shadeRatio
            coordinates = route.coordinates
            shade_points = shadePoints
        }
    }

    struct Point {
        let lat: Double
        let lon: Double

        init(_ coordinate: CLLocationCoordinate2D) {
            lat = coordinate.latitude
            lon = coordinate.longitude
        }
    }

    struct Response {
        let daylight: Bool?
        let shortest: Leg?
        let shady: Leg?
        let headline: String
        let from: Point?
        let to: Point?
    }

    static func fetch(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                      at date: Date?) async throws -> Response {
        func response(shortest: Leg, shady: Leg? = nil, daylight: Bool? = nil,
                      headline: String) -> Response {
            Response(daylight: daylight, shortest: shortest, shady: shady, headline: headline,
                     from: Point(from), to: Point(to))
        }

        async let ordinary = RegionalAPI.walkingRoute(from: from, to: to, profile: "walking")
        let distance = CourseRepository.meters(from.latitude, from.longitude, to.latitude, to.longitude)
        if distance > RegionalAPI.shadeProfileMaxSeparationM {
            let route = try await ordinary
            let shortest = try Leg(route: route, shadeRatio: nil)
            return response(shortest: shortest, headline: "日陰の比較は直線1.5 km以内です")
        }

        let slot = date.map { RegionalAPI.slotString(for: $0) }
        async let environmental = RegionalAPI.walkingRoute(from: from, to: to, profile: "shade", slot: slot)
        let ordinaryRoute = try await ordinary
        let shortest = try Leg(route: ordinaryRoute, shadeRatio: nil)
        let shadeRoute: RegionalAPI.WalkingRoute
        do {
            shadeRoute = try await environmental
        } catch {
            try Task.checkCancellation()
            if let failure = error as? RegionalAPI.Failure,
               case let .http(status, code) = failure, status == 404, code == "snapshot_unavailable" {
                return response(shortest: shortest, headline: "指定した時刻の日射データがありません")
            }
            return response(shortest: shortest, headline: "日陰ルートを取得できませんでした")
        }
        guard let env = shadeRoute.properties?.environment else {
            return response(shortest: shortest, headline: "日射の比較データがありません")
        }
        guard env.isComparable else {
            let reason = RegionalPlanner.reason(for: env.selection_state)
            return response(shortest: shortest, daylight: env.daylight,
                            headline: reason.isEmpty ? "日射の比較データが足りません" : reason)
        }
        let matchingDistance = env.shortest_distance_m.map { $0 == ordinaryRoute.properties?.distance_m } == true
        let shortestRatio = matchingDistance ? ratio(env.shortest_metrics) : nil
        let measuredShortest = try Leg(route: ordinaryRoute, shadeRatio: shortestRatio)
        let samples = try? await RegionalPlanner.sampleShade(along: shadeRoute.coordinates,
                                                            slot: env.slot_utc ?? slot)
        try Task.checkCancellation()
        let shady = try Leg(route: shadeRoute, shadeRatio: ratio(env.metrics), shadePoints: samples)
        let headline = env.selected_alternative == true
            ? "最短ルートと日射を抑えたルートを比較"
            : "この条件では最短ルートを選びました"
        return response(shortest: measuredShortest, shady: shady, daylight: env.daylight, headline: headline)
    }

    private static func ratio(_ metrics: RegionalAPI.RouteMetrics?) -> Double? {
        guard let metrics, let coverage = metrics.solarCoverage, coverage >= 0.8,
              let value = metrics.low_direct_sun_fraction, value.isFinite, (0...1).contains(value) else {
            return nil
        }
        return value
    }
}
