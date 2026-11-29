import Foundation
import CoreLocation

/// 「A→B を、最短と日陰で比べる」の結果。どの経路で取れたかを必ず持って回る。
struct RouteComparison {

    /// 出どころは2つだけ（自前AWSの段は 2026-11-29 に閉じた）
    enum Source: String {
        case regional, onDevice
        var label: String {
            switch self {
            case .regional: return "チームAPI"
            case .onDevice: return "端末のデータ"
            }
        }
    }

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

    var source: Source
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
    var slot: String?

    /// 余計にかかる時間（分）。どちらかが無ければ nil
    var extraMinutes: Double? {
        guard let a = shortest?.minutes, let b = shade?.minutes else { return nil }
        return max(0, b - a)
    }
}

/// 三段構え（崩さない）:
/// 1. チームの本番 API（端末にクライアント証明書がある時だけ）
/// 2. 自前 AWS Lambda（`/v1/route`）
/// 3. 同梱データ（道のつながりは持っていないので、経路は作らず正直にそう言う）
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

    /// 二段構え:
    /// 1. チームの本番 API（端末にクライアント証明書がある時だけ）
    /// 2. 端末の中だけで完結する計算（`LocalRouter`。**自前サーバは一切呼ばない**）
    static func compare(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                        at date: Date) async -> RouteComparison {
        if RegionalAPI.isEnrolled {
            do { return try await fromRegional(from: from, to: to, at: date) }
            catch {
                let m = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                print("[RouteCompare] チームAPIに届きません。端末の中だけで出します: \(m)")
                // 落ちた事は隠さないが、経路は端末で出す（デモが死なないように）
                var r = await onDevice(from: from, to: to, at: date)
                r.note = [r.note, "チームAPIには届きませんでした（" + m + "）"]
                    .compactMap { $0 }.joined(separator: "・")
                return r
            }
        }
        return await onDevice(from: from, to: to, at: date)
    }

    /// 2段目。重いので背景で回す（影を焼くのが主な時間）。
    private static func onDevice(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                                 at date: Date) async -> RouteComparison {
        await Task.detached(priority: .userInitiated) {
            do { return try LocalRouter.compare(from: from, to: to, at: date) }
            catch {
                return RouteComparison(source: .onDevice,
                                       headline: "いまは経路を出せません",
                                       shortest: nil, shade: nil, environment: nil,
                                       note: (error as? LocalizedError)?.errorDescription ?? "\(error)",
                                       from: from, to: to, slot: nil)
            }
        }.value
    }

    // MARK: - 1段目: チームの本番 API

    /// `profile=walking`（最短）と `profile=shade`（日陰）を**同じ slot** で引いて並べる。
    /// 通信は 2 本＋塗り分けのサンプル最大 2 本＝4 本（WAF は 60秒・同一IPで約100）。
    private static func fromRegional(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                                     at date: Date) async throws -> RouteComparison {
        let slot = await RegionalAPI.latestSlot(fallback: date)

        // 最短は `profile=walking`。**slot を付けると 400 invalid_walking_profile**
        async let shortestTask = RegionalAPI.walkingRoute(from: from, to: to, profile: .walking, slot: nil)
        async let shadeTask = RegionalAPI.walkingRoute(from: from, to: to, profile: .shade, slot: slot)
        let shortestRoute = try await shortestTask
        let shadeRoute = try await shadeTask

        let env = shadeRoute.properties?.environment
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
        if env?.isComparable == true {
            shadeLeg.lowDirectSunFraction = env?.metrics?.low_direct_sun_fraction
            shortestLeg.lowDirectSunFraction = env?.shortest_metrics?.low_direct_sun_fraction
        }

        // 線の塗り分け（ラスタ全体は落とさない。16点×2回まで）
        if let pts = try? await sampleShade(along: shadeLeg.coordinates, slot: env?.slot_utc ?? slot) {
            shadeLeg.shadePoints = pts.isEmpty ? nil : pts
        }

        let headline = headlineForRegional(env: env, shade: shadeLeg, shortest: shortestLeg)
        let note: String? = {
            guard let env else { return "環境の情報が返りませんでした" }
            if env.isComparable { return nil }
            let r = reason(for: env.selection_state)
            return r.isEmpty ? "測れた範囲が足りず、割合は出せません" : r
        }()

        if RegionalAPI.telemetryOptIn {
            Task { await RegionalAPI.reportRouteSearch(from: from, to: to, profile: .shade) }
        }

        return RouteComparison(source: .regional, headline: headline,
                               shortest: shortestLeg, shade: shadeLeg, environment: env,
                               note: note, from: from, to: to, slot: env?.slot_utc ?? slot)
    }

    /// 返ってきた数字だけで1行を組む。**無い数字は作らない**（割合が nil なら率を言わない）。
    private static func headlineForRegional(env: RegionalAPI.RouteEnvironment?,
                                            shade: RouteComparison.Leg,
                                            shortest: RouteComparison.Leg) -> String {
        if let env, env.isDaylight == false { return "いまは夜間です（日なたはありません）" }
        guard let env, env.isComparable,
              let now = shade.lowDirectSunFraction, let base = shortest.lowDirectSunFraction else {
            return "日陰の差は不明です"
        }
        let gain = (now - base) * 100
        let extra = max(0, (shade.minutes ?? 0) - (shortest.minutes ?? 0))
        if env.selected_alternative != true || gain < 0.5 {
            return "最短のままで日陰\(Int(now * 100))%"
        }
        if extra < 0.5 {
            return "同じ時間で日陰\(Int(base * 100))%→\(Int(now * 100))%"
        }
        return "+\(String(format: "%.0f", extra))分で日陰\(Int(base * 100))%→\(Int(now * 100))%"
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
            for s in resp.samples {
                guard let c = s.coordinate2D else { continue }
                // 値が取れていない点は「日陰」と断言しない（日向側に倒す）
                out.append(ShadePoint(lat: c.latitude, lon: c.longitude, shade: s.isLowDirectSun ?? false))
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

// MARK: - 散歩（explore）

/// `/v1/routes/walking/explore` の結果。相手側はまだ実装中なので、
/// 失敗したら**同梱のコース4本に黙って落ちる**（落ちたことだけ画面の隅に出す）。
struct ExploreResult {
    var source: RouteComparison.Source
    var coordinates: [CLLocationCoordinate2D]
    var distanceM: Double?
    var durationS: Double?
    var mode: RegionalAPI.ExploreMode
    var seed: UInt32?
    /// bedrock / landmark_fallback / network_fallback
    var destinationSelection: String?
    var landmarks: [RegionalAPI.ExploreLandmark]
    var note: String?
    /// 同梱に落ちた時のコース
    var course: Course?

    var minutes: Double? { durationS.map { $0 / 60 } }
}

enum Explorer {
    static func explore(from: CLLocationCoordinate2D, distanceM: Int,
                        mode: RegionalAPI.ExploreMode, seed: UInt32?,
                        bundledFallback: () -> Course?) async -> ExploreResult {
        if RegionalAPI.isEnrolled {
            do {
                var r = try await RegionalAPI.explore(from: from, distanceM: distanceM, mode: mode, seed: seed)
                // 罠（2026-11-29 実測）: `mode=loop` は 1200m / 800m / seed を変えても
                // **422 route_search_limit** で返らない（向こうの探索予算）。
                // loop を頼まれて 422 が来たら one_way に落とす（黙って諦めない）。
                if r.coordinates.count < 2, mode == .loop {
                    r = try await RegionalAPI.explore(from: from, distanceM: distanceM,
                                                      mode: .one_way, seed: seed)
                }
                let coords = r.coordinates
                if coords.count >= 2 {
                    return ExploreResult(source: .regional, coordinates: coords,
                                         distanceM: r.properties?.distance_m,
                                         durationS: r.properties?.estimated_duration_s,
                                         mode: RegionalAPI.ExploreMode(rawValue: r.mode ?? mode.rawValue) ?? mode,
                                         seed: r.seed,
                                         destinationSelection: r.destination_selection,
                                         landmarks: r.landmarks ?? [],
                                         note: nil, course: nil)
                }
            } catch {
                let code = (error as? RegionalAPI.Failure)?.code
                if mode == .loop, code == "route_search_limit" || (error as? RegionalAPI.Failure)?.status == 422 {
                    // loop が返らないのは既知（上のコメント）。片道でもう一度だけ試す
                    if let r = try? await RegionalAPI.explore(from: from, distanceM: distanceM,
                                                             mode: .one_way, seed: seed),
                       r.coordinates.count >= 2 {
                        return ExploreResult(source: .regional, coordinates: r.coordinates,
                                             distanceM: r.properties?.distance_m,
                                             durationS: r.properties?.estimated_duration_s,
                                             mode: .one_way, seed: r.seed,
                                             destinationSelection: r.destination_selection,
                                             landmarks: r.landmarks ?? [],
                                             note: "一周は向こうがまだ返せないので片道にしました",
                                             course: nil)
                    }
                }
                print("[Explorer] explore に届きません。同梱のコースに落とします: \(error)")
            }
        }
        let c = bundledFallback()
        return ExploreResult(source: .onDevice,
                             coordinates: c?.coordinates ?? [],
                             distanceM: c.map { Double($0.distance_m) },
                             durationS: c.map { Double($0.duration_min) * 60 },
                             mode: mode, seed: seed, destinationSelection: nil, landmarks: [],
                             note: "端末に入っているコースです", course: c)
    }
}
