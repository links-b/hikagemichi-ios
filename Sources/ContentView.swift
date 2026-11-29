import SwiftUI
import MapKit

struct ContentView: View {
    @StateObject private var location = LocationProvider()
    @State private var course: Course? = nil
    @State private var selectedSpot = 0
    @State private var hour: Double = ContentView.initialHour()
    @State private var shadows: [MKPolygon] = []
    @State private var sun: SolarPosition? = nil
    @State private var liveShadeRatio: Double? = nil
    @State private var showCredits = false
    @State private var computing = false
    @State private var apiSun: CoursesResponse.Sun? = nil
    @State private var isLive = false
    @State private var fetchTask: Task<Void, Never>? = nil

    private let repo = CourseRepository.shared

    var body: some View {
        ZStack(alignment: .top) {
            MapScreen(course: course, shadows: shadows,
                      spots: course?.spots ?? [], selectedIndex: $selectedSpot)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomPanel
            }
        }
        .background(Theme.surface)
        .sheet(isPresented: $showCredits) { CreditsView() }
        .task {
            location.start()
            await recomputeShadows()
            // デモ・スクリーンショット用: 起動直後にコースを1本選んだ状態にする
            if ProcessInfo.processInfo.arguments.contains("-autocourse") { pickCourse() }
            await fetchFromAPI()
        }
        .onChange(of: hour) { _, _ in
            Task { await recomputeShadows() }   // 手元の計算で即座に影を描き直す
            scheduleFetch()                      // API の実測値はあとから上書きする
        }
        .onChange(of: course?.id) { _, _ in Task { await recomputeRatio() } }
    }

    // MARK: - 上部

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            if let course {
                VStack(alignment: .leading, spacing: 3) {
                    Text(course.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(summaryLine(course))
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.surface.opacity(0.96))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(course.name)。距離\(Fmt.meters(Double(course.distance_m)))、所要\(course.duration_min)分。"
                    + "\(shadeSpeech(course))。太陽高度\(Int(sunAltitude.rounded()))度。"
                    + (isLive ? "最新のデータです。" : "端末に入っているデータです。"))
            }
            Spacer(minLength: 0)
            Button { showCredits = true } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
                    .background(Theme.surface.opacity(0.96))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
            }
            .accessibilityLabel("出典とクレジット")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: - 下部

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            if let course {
                SpotCardsView(course: course, selectedIndex: $selectedSpot)
            }
            VStack(spacing: 10) {
                timeRow
                Button {
                    pickCourse()
                } label: {
                    Text(course == nil ? "散歩コースを提案" : "別のコースを提案")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 56)
                        .background(Theme.routeBlue)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .accessibilityLabel(course == nil ? "散歩コースを提案する" : "別の散歩コースを提案する")
                .accessibilityHint("現在地の近くで日陰の多いコースを1本選びます")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(
                Theme.surface
                    .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.hairline), alignment: .top)
                    .ignoresSafeArea(edges: .bottom))
        }
    }

    private var timeRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("時刻")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                Text(timeLabel)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(sunLabel)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .accessibilityLabel(sunAltitude <= 3
                        ? "太陽が低く、影が長すぎます"
                        : "太陽高度\(Int(sunAltitude.rounded()))度")
            }
            Slider(value: $hour, in: 5...19, step: 0.25)
                .tint(Color(white: 0.45))
                .accessibilityLabel("時刻")
                .accessibilityValue(timeLabel)
                .accessibilityHint("動かすと建物の影が動きます")
        }
    }

    private var timeLabel: String {
        let h = Int(hour), m = Int((hour - Double(h)) * 60)
        return String(format: "%d:%02d", h, m)
    }

    /// API が返した太陽高度を優先し、無ければ手元の計算値。
    private var sunAltitude: Double { apiSun?.elevation_deg ?? sun?.altitudeDeg ?? 0 }

    private var sunLabel: String {
        if sunAltitude <= 3 { return "太陽が低く、影が長すぎます" }
        return "太陽高度 \(Int(sunAltitude.rounded()))°"
    }

    /// API の実測値 → 手元の計算値 → データ同梱の基準値 の順。
    private func shadeRatio(_ c: Course) -> Double? {
        c.shade_ratio_now ?? liveShadeRatio ?? c.shade_ratio
    }

    /// 太陽が低いときは率を出さない（日没前後はどこも日陰で、数字に意味が無い）
    private var isLowSun: Bool { sunAltitude < 5 }

    private func summaryLine(_ c: Course) -> String {
        let head = "\(Fmt.meters(Double(c.distance_m)))・\(c.duration_min)分・"
        let shade = isLowSun
            ? "日没前後でどこも日陰（\(timeLabel)）"
            : "日陰率 \(Fmt.percent(shadeRatio(c)))（\(timeLabel)）"
        return head + shade + (isLive ? "" : "・端末のデータ")
    }

    private func shadeSpeech(_ c: Course) -> String {
        if isLowSun { return "\(timeLabel)は日没前後で、どこも日陰です" }
        var t = "\(timeLabel)時点の日陰率\(Fmt.percent(shadeRatio(c)))"
        if let center = c.shade_ratio_centerline_now {
            t += "。道の中心だけで見ると\(Fmt.percent(center))"
        }
        return t
    }

    // MARK: - API

    /// スライダーを動かすたびに叩かないよう、少し置いてから1回だけ取りに行く。
    private func scheduleFetch() {
        fetchTask?.cancel()
        fetchTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            if Task.isCancelled { return }
            await fetchFromAPI()
        }
    }

    private func fetchFromAPI() async {
        let at = Self.date(for: hour)
        let here = location.coordinate
        guard let resp = await repo.refreshFromAPI(lat: here.latitude, lon: here.longitude, at: at) else {
            isLive = false
            return
        }
        apiSun = resp.sun
        isLive = true
        // いま選んでいるコースを、同じ id の新しい方（shade_points つき）に差し替える
        if let id = course?.id, let fresh = repo.courses.first(where: { $0.id == id }) {
            course = fresh
        }
    }

    // MARK: - 動き

    private func pickCourse() {
        let ranked = repo.rankedCourses(nearestTo: location.coordinate.latitude,
                                  longitude: location.coordinate.longitude)
        guard !ranked.isEmpty else { return }
        // 近い順の上位3本のうち、いまの時刻でいちばん日陰の多いものを選ぶ。
        // 同じボタンをもう一度押したら次の候補に送る。
        let pool = Array(ranked.prefix(3))
        if let current = course, let idx = pool.firstIndex(of: current) {
            course = pool[(idx + 1) % pool.count]
        } else {
            let best = pool.max { a, b in
                (ShadowEngine.shadeRatio(course: a, shadows: shadows) ?? a.shade_ratio ?? 0)
                    < (ShadowEngine.shadeRatio(course: b, shadows: shadows) ?? b.shade_ratio ?? 0)
            }
            course = best ?? pool[0]
        }
        selectedSpot = 0
    }

    private func recomputeShadows() async {
        guard !computing else { return }
        computing = true
        let date = Self.date(for: hour)
        let center = location.coordinate
        let buildings = repo.buildings
        let result = await Task.detached(priority: .userInitiated) {
            ShadowEngine.shadows(buildings: buildings, date: date,
                                 latitude: center.latitude, longitude: center.longitude)
        }.value
        shadows = result.polygons
        sun = result.sun
        computing = false
        await recomputeRatio()
    }

    private func recomputeRatio() async {
        guard let course else { liveShadeRatio = nil; return }
        let polys = shadows
        liveShadeRatio = await Task.detached(priority: .utility) {
            ShadowEngine.shadeRatio(course: course, shadows: polys)
        }.value
    }

    // MARK: - 時刻

    private static func initialHour() -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let c = cal.dateComponents([.hour, .minute], from: Date())
        let h = Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60
        return min(19, max(5, (h * 4).rounded() / 4))
    }

    private static func date(for hour: Double) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let h = Int(hour), m = Int((hour - Double(h)) * 60)
        return cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
    }
}
