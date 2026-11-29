import Foundation
import CoreLocation

/// 「A→B を、最短と日陰で比べる」の結果。どの経路で取れたかを必ず持って回る。
struct RouteComparison {
    let id = UUID()

    struct Leg {
        var coordinates: [CLLocationCoordinate2D]
        var distanceM: Double?
        var durationS: Double?
        /// 線の塗り分け用（サーバの実測）。無ければ一色で引く
        var shadePoints: [ShadePoint]?
        /// 日陰（直達日射 50 W/m² 以下）を歩ける割合。**作れない時は nil のまま**
        var lowDirectSunFraction: Double?

        var minutes: Double? { durationS.map { $0 / 60 } }
    }

    /// 画面に大きく出す1行。Lambda の時はサーバの文字列をそのまま、
    /// 本番 API の時は返ってきた数字だけで組む（無い数字は作らない）。
    var headline: String
    var shortest: Leg?
    var shade: Leg?
    /// 本番 API の時だけ。`selection_state` などを**ごまかさずに**出す
    var environment: RegionalAPI.RouteEnvironment?
    /// 「比べられませんでした」の理由や、落ちた経路の説明
    var note: String?
    var from: CLLocationCoordinate2D?
    var to: CLLocationCoordinate2D?

    var hasIdenticalPaths: Bool {
        guard let shortest, let shade else { return false }
        return shortest.coordinates.elementsEqual(shade.coordinates) {
            $0.latitude == $1.latitude && $0.longitude == $1.longitude
        }
    }
}

enum RouteCompare {

    /// `selection_state` を人の言葉に。**数字をごまかさない**ための対応表。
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

    static func compare(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                        slot: String) async throws -> RouteComparison {
        // 最短は `profile=walking`。**slot を付けると 400 invalid_walking_profile**
        async let shortestTask = requestedRoute(from: from, to: to, profile: .walking, slot: nil)
        async let shadeTask = requestedRoute(from: from, to: to, profile: .shade, slot: slot)
        let shortestRoute = try await shortestTask
        let shadeRoute = try await shadeTask

        guard shortestRoute.profile == "walking", shadeRoute.profile == "shade",
              shortestRoute.coordinates.count >= 2, shadeRoute.coordinates.count >= 2,
              let env = shadeRoute.properties?.environment, env.slot_utc == slot else {
            throw RegionalAPI.Failure.malformed("経路の種類・形状・スロットが応答に揃っていません")
        }
        var shadeLeg = RouteComparison.Leg(coordinates: shadeRoute.coordinates,
                                           distanceM: shadeRoute.properties?.distance_m,
                                           durationS: shadeRoute.properties?.estimated_duration_s,
                                           shadePoints: nil,
                                           lowDirectSunFraction: nil)
        var shortestLeg = RouteComparison.Leg(coordinates: shortestRoute.coordinates,
                                              distanceM: shortestRoute.properties?.distance_m,
                                              durationS: shortestRoute.properties?.estimated_duration_s,
                                              shadePoints: nil,
                                              lowDirectSunFraction: nil)
        // 割合は `compared` かつ solar の被覆率 80% 以上の時だけ（それ以外は nil のまま＝「不明」）
        if env.isComparable {
            shadeLeg.lowDirectSunFraction = env.metrics?.low_direct_sun_fraction
            shortestLeg.lowDirectSunFraction = env.shortest_metrics?.low_direct_sun_fraction
        }

        var notes: [String] = []
        if !env.isComparable {
            let explanation = reason(for: env.selection_state)
            notes.append(explanation.isEmpty ? "測れた範囲が足りず、割合は出せません" : explanation)
        }

        do {
            let samples = try await sampleShade(along: shadeLeg.coordinates, slot: slot)
            shadeLeg.shadePoints = samples
            if !samples.contains(where: { $0.shade != nil }) {
                notes.append("この経路に公開された日射サンプルがありません")
            }
        } catch {
            try Task.checkCancellation()
            notes.append("沿道の日射を取得できません（\(RegionalAPI.message(for: error))）")
        }

        let headline = headlineForRegional(env: env, shade: shadeLeg, shortest: shortestLeg)

        if RegionalAPI.telemetryOptIn {
            Task { await RegionalAPI.reportRouteSearch(from: from, to: to, profile: .shade) }
        }

        return RouteComparison(headline: headline,
                               shortest: shortestLeg, shade: shadeLeg, environment: env,
                               note: notes.isEmpty ? nil : notes.joined(separator: "・"),
                               from: from, to: to)
    }

    private static func requestedRoute(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                                       profile: RegionalAPI.WalkingProfile,
                                       slot: String?) async throws -> RegionalAPI.WalkingRoute {
        // The API refills two credits per second. Each profile waits independently, so
        // a completed shortest route is kept while the environmental profile waits.
        for seconds in [8, 40] {
            do {
                return try await RegionalAPI.walkingRoute(from: from, to: to, profile: profile, slot: slot)
            } catch RegionalAPI.Failure.http(429, "request_budget_exhausted") {
                try await Task.sleep(for: .seconds(seconds))
            }
        }
        return try await RegionalAPI.walkingRoute(from: from, to: to, profile: profile, slot: slot)
    }

    /// 返ってきた数字だけで1行を組む。**無い数字は作らない**（割合が nil なら率を言わない）。
    private static func headlineForRegional(env: RegionalAPI.RouteEnvironment,
                                            shade: RouteComparison.Leg,
                                            shortest: RouteComparison.Leg) -> String {
        if env.daylight == false { return "選んだスロットは夜間です" }
        guard env.isComparable,
              let now = shade.lowDirectSunFraction, let base = shortest.lowDirectSunFraction else {
            return "日陰の差は不明です"
        }
        if env.selected_alternative == false { return "比較の結果、最短ルートと同じ・日陰\(Fmt.percent(now))" }
        return "日陰\(Fmt.percent(base)) → \(Fmt.percent(now))"
    }

    /// 間引いて `/v1/samples` を叩く（1回16点・最大2回＝32点）。
    private static func sampleShade(along coords: [CLLocationCoordinate2D],
                                    slot: String?) async throws -> [ShadePoint] {
        let maxRequests = 2
        let budget = RegionalAPI.maxSamplesPerRequest * maxRequests
        let picked = thin(coords, to: budget)
        guard picked.count >= 2 else { return [] }
        var out: [ShadePoint] = []
        var i = 0
        while i < picked.count {
            let chunk = Array(picked[i..<min(i + RegionalAPI.maxSamplesPerRequest, picked.count)])
            let resp = try await RegionalAPI.samples(points: chunk, slot: slot)
            guard resp.slot_utc == slot, resp.samples.count == chunk.count else {
                throw RegionalAPI.Failure.malformed("日射サンプルのスロットまたは件数が一致しません")
            }
            for s in resp.samples {
                guard let c = s.coordinate2D else { continue }
                out.append(ShadePoint(lat: c.latitude, lon: c.longitude, shade: s.isLowDirectSun))
            }
            i += RegionalAPI.maxSamplesPerRequest
        }
        return out
    }

    static func thin(_ coords: [CLLocationCoordinate2D], to n: Int) -> [CLLocationCoordinate2D] {
        guard coords.count > n, n >= 2 else { return coords }
        var out: [CLLocationCoordinate2D] = []
        for i in 0..<n {
            let idx = Int((Double(i) / Double(n - 1)) * Double(coords.count - 1))
            out.append(coords[idx])
        }
        return out
    }
}
