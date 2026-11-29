import Foundation
import CoreLocation

/// コースの各スポットを順につなぐ形で、チームの Regional API に
/// `profile=shade` の歩行経路を引いてもらう。
///
/// 1回押すごとの通信は「脚の数（3〜4）＋サンプル最大4」＝10本以内に抑える
/// （WAF が 60秒・同一IPあたり約100リクエストで効くため）。
enum RegionalPlanner {

    struct Plan {
        var coordinates: [CLLocationCoordinate2D]
        var distanceM: Double
        var durationS: Double
        var slot: String?
        var daylight: Bool
        var sunElevationDeg: Double?
        /// 全部の脚が `compared` で、solar の被覆率も足りていたか
        var comparable: Bool
        /// 比べられなかった理由（画面に出す1行）
        var notComparableReason: String?
        /// 直達日射が少なかった割合（comparable のときだけ）
        var lowDirectSunFraction: Double?
        /// 線の塗り分け用（サーバの実測値）
        var shadePoints: [ShadePoint]?
        var selectedAlternative: Bool
    }

    /// `selection_state` を人の言葉に。
    static func reason(for state: String?) -> String {
        switch state {
        case "no_daylight":               return "夜間のため比べられませんでした"
        case "insufficient_data":         return "このデータでは比べられませんでした（データが足りません）"
        case "no_comparable_alternative": return "比べられる別ルートがありませんでした"
        case "sample_budget_exceeded":    return "このデータでは比べられませんでした（測る点が多すぎます）"
        case "compared":                  return ""
        default:                          return "このデータでは比べられませんでした"
        }
    }

    static func plan(course: Course, slot: String?) async throws -> Plan {
        let waypoints = course.spots.map(\.coordinate)
        guard waypoints.count >= 2 else { throw RegionalAPI.Failure.transport("スポットが足りません") }

        var coords: [CLLocationCoordinate2D] = []
        var distance = 0.0
        var duration = 0.0
        var comparable = true
        var reasonText: String? = nil
        var weightedLowSun = 0.0
        var weightedBase = 0.0
        var daylight = true
        var sunElev: Double? = nil
        var usedSlot: String? = nil
        var selectedAlternative = false

        for i in 0..<(waypoints.count - 1) {
            let legs = split(from: waypoints[i], to: waypoints[i + 1])
            for (a, b) in legs {
                let route = try await RegionalAPI.walkingRoute(from: a, to: b, profile: "shade", slot: slot)
                let pts = route.coordinates
                if coords.isEmpty { coords = pts }
                else { coords.append(contentsOf: pts.dropFirst()) }   // 継ぎ目の重複を外す

                let props = route.properties
                let d = props?.distance_m ?? 0
                distance += d
                duration += props?.estimated_duration_s ?? 0

                if let env = props?.environment {
                    usedSlot = usedSlot ?? env.slot_utc
                    daylight = daylight && env.isDaylight
                    if sunElev == nil { sunElev = env.sun_elevation_deg }
                    selectedAlternative = selectedAlternative || (env.selected_alternative ?? false)
                    if env.isComparable, let frac = env.metrics?.low_direct_sun_fraction {
                        weightedLowSun += frac * max(d, 1)
                        weightedBase += max(d, 1)
                    } else {
                        comparable = false
                        if reasonText == nil {
                            let r = reason(for: env.selection_state)
                            reasonText = r.isEmpty ? "このデータでは比べられませんでした（測れた範囲が足りません）" : r
                        }
                    }
                } else {
                    comparable = false
                    reasonText = reasonText ?? "このデータでは比べられませんでした"
                }
            }
        }

        guard coords.count >= 2 else { throw RegionalAPI.Failure.transport("経路が返りませんでした") }

        let shadePoints = try? await sampleShade(along: coords, slot: usedSlot ?? slot)

        return Plan(coordinates: coords,
                    distanceM: distance,
                    durationS: duration,
                    slot: usedSlot ?? slot,
                    daylight: daylight,
                    sunElevationDeg: sunElev,
                    comparable: comparable && weightedBase > 0,
                    notComparableReason: comparable ? nil : reasonText,
                    lowDirectSunFraction: weightedBase > 0 ? weightedLowSun / weightedBase : nil,
                    shadePoints: shadePoints,
                    selectedAlternative: selectedAlternative)
    }

    /// 環境プロファイルは直線 1.5km まで。超えるぶんは中点で割る。
    private static func split(from a: CLLocationCoordinate2D,
                              to b: CLLocationCoordinate2D) -> [(CLLocationCoordinate2D, CLLocationCoordinate2D)] {
        let d = CourseRepository.meters(a.latitude, a.longitude, b.latitude, b.longitude)
        guard d > RegionalAPI.shadeProfileMaxSeparationM else { return [(a, b)] }
        let n = min(3, Int(ceil(d / RegionalAPI.shadeProfileMaxSeparationM)))
        var out: [(CLLocationCoordinate2D, CLLocationCoordinate2D)] = []
        var prev = a
        for k in 1...n {
            let t = Double(k) / Double(n)
            let next = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                              longitude: a.longitude + (b.longitude - a.longitude) * t)
            out.append((prev, next))
            prev = next
        }
        return out
    }

    /// 線の塗り分け用に、経路上を間引いてサーバの実測を取る。
    /// **ラスタ全体は落とさない。** 1回16点・最大4回＝64点まで。
    private static let maxSampleRequests = 4

    private static func sampleShade(along coords: [CLLocationCoordinate2D],
                                    slot: String?) async throws -> [ShadePoint] {
        let budget = RegionalAPI.maxSamplesPerRequest * maxSampleRequests
        let picked = thin(coords, to: budget)
        guard picked.count >= 2 else { return [] }

        var out: [ShadePoint] = []
        var index = 0
        while index < picked.count {
            let chunk = Array(picked[index..<min(index + RegionalAPI.maxSamplesPerRequest, picked.count)])
            let resp = try await RegionalAPI.samples(points: chunk, slot: slot)
            for s in resp.samples {
                guard let c = s.coordinate2D else { continue }
                // 値が取れていない点は「日陰」と断言しない（日向側に倒す）
                out.append(ShadePoint(lat: c.latitude, lon: c.longitude, shade: s.isLowDirectSun ?? false))
            }
            index += RegionalAPI.maxSamplesPerRequest
        }
        return out
    }

    /// 端点を残したまま等間隔に間引く
    private static func thin(_ coords: [CLLocationCoordinate2D], to n: Int) -> [CLLocationCoordinate2D] {
        guard coords.count > n, n >= 2 else { return coords }
        var out: [CLLocationCoordinate2D] = []
        for i in 0..<n {
            let idx = Int((Double(i) / Double(n - 1)) * Double(coords.count - 1))
            out.append(coords[idx])
        }
        return out
    }
}

extension Course {
    /// Regional API が引き直した経路で、このコースを置き換えたもの。
    /// 名前・紹介文・スポットは手元のまま。
    func overlayingRegional(_ plan: RegionalPlanner.Plan) -> Course {
        Course(id: id, name: name, summary: summary,
               distance_m: plan.distanceM > 0 ? Int(plan.distanceM.rounded()) : distance_m,
               duration_min: plan.durationS > 0 ? max(1, Int((plan.durationS / 60).rounded())) : duration_min,
               shade_ratio: shade_ratio,
               polyline: plan.coordinates.map { [$0.latitude, $0.longitude] },
               spots: spots,
               shade_ratio_now: plan.comparable ? plan.lowDirectSunFraction : nil,
               shade_ratio_centerline_now: nil,
               shade_points: (plan.shadePoints?.isEmpty == false) ? plan.shadePoints : nil,
               distance_from_you_m: distance_from_you_m,
               rank: rank)
    }
}
