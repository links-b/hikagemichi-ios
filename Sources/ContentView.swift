import SwiftUI
import MapKit
import CoreLocation

struct ContentView: View {
    @StateObject private var location = LocationProvider()
    @State private var course: Course? = nil
    @State private var selectedSpot = 0
    @State private var hour: Double = ContentView.initialHour()
    @StateObject private var shadowModel = ShadowModel()
    /// いま地図に映っている範囲。影はこの範囲ぶんだけ作る
    @State private var visibleRect: MKMapRect = .null
    @State private var liveShadeRatio: Double? = nil
    @State private var showCredits = false
    @State private var apiSun: CoursesResponse.Sun? = nil
    @State private var isLive = false
    @State private var fetchTask: Task<Void, Never>? = nil
    @State private var tier: DataTier = .bundled
    /// 「比べられませんでした」の1行（0% と出さないため）
    @State private var shadeNotice: String? = nil

    // --- 2点間（最短 vs 日陰）---
    @State private var mode: Mode = .pair
    @State private var route: RouteAPI.Response? = nil
    @State private var routeError: String? = nil
    @State private var routeLoading = false
    @State private var destination: Spot? = nil
    @State private var routeTask: Task<Void, Never>? = nil

    /// 画面の切り替え。発表では「2点間」を先に見せる。
    enum Mode: String, CaseIterable, Identifiable {
        case pair, course
        var id: String { rawValue }
        var label: String { self == .pair ? "2点間" : "散歩コース" }
    }

    /// どこのデータで描いているか。1=チームの本番API、2=Lambda、3=同梱
    enum DataTier: String {
        case regional, lambda, bundled
        var label: String {
            switch self {
            case .regional: return "チームAPI"
            case .lambda:   return "AWS"
            case .bundled:  return "端末のデータ"
            }
        }
    }

    private let repo = CourseRepository.shared

    var body: some View {
        ZStack(alignment: .top) {
            MapScreen(course: mode == .course ? course : nil, field: shadowModel.field,
                      spots: mode == .course ? (course?.spots ?? []) : [],
                      route: mode == .pair ? route : nil,
                      selectedIndex: $selectedSpot,
                      onVisibleRectChange: { rect in
                          visibleRect = rect
                          requestShadows()
                      })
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
            Perf.log(String(format: "起動→UI が出るまで %.0fms", (CFAbsoluteTimeGetCurrent() - Launch.start) * 1000))
            requestShadows()
            // デモ・スクリーンショット用: 起動直後にコースを1本選んだ状態にする
            if ProcessInfo.processInfo.arguments.contains("-autocourse") { pickCourse() }
            if ProcessInfo.processInfo.arguments.contains("-benchslider") { benchSlider() }
            if destination == nil { destination = defaultDestination }
            requestRoute()
            await refreshData()
        }
        .onChange(of: destination?.id) { _, _ in requestRoute() }
        .onChange(of: location.isReal) { _, _ in requestRoute() }
        .onChange(of: mode) { _, _ in if mode == .pair { requestRoute() } }
        .onChange(of: hour) { _, _ in
            requestShadows()     // ドラッグ中は手元の計算だけで描く
        }
        .onChange(of: shadowModel.field?.signature) { _, _ in
            Task { await recomputeRatio() }
        }
        .onChange(of: course?.id) { _, _ in
            Task { await recomputeRatio() }
            scheduleFetch()      // 選び直したコースの実測を取りに行く
        }
    }

    // MARK: - 上部

    private var topBar: some View {
        VStack(spacing: 8) {
            Picker("表示", selection: $mode) {
                ForEach(Mode.allCases) { m in Text(m.label).tag(m) }
            }
            .pickerStyle(.segmented)
            .background(Theme.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityLabel("表示の切り替え")
            courseBadgeRow
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var courseBadgeRow: some View {
        HStack(alignment: .top, spacing: 10) {
            if let course, mode == .course {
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
    }

    // MARK: - 下部

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            if let course, mode == .course {
                SpotCardsView(course: course, selectedIndex: $selectedSpot)
            }
            VStack(spacing: 10) {
                if mode == .pair { pairPanel } else { timeRow }
                if mode == .course {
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

    // MARK: - 2点間（最短 vs 日陰）

    /// 目的地の候補。同梱コースのスポットから、出発地と同じ所（発着点）を除いて名前で重複を落とす。
    /// フリーワード検索は今回作らない。
    private var destinations: [Spot] {
        var seen = Set<String>()
        var out: [Spot] = []
        for c in repo.courses {
            for sp in c.spots {
                let name = sp.name.replacingOccurrences(of: "（ゴール）", with: "")
                if CourseRepository.meters(sp.lat, sp.lon,
                                           LocationProvider.venue.latitude,
                                           LocationProvider.venue.longitude) < 80 { continue }
                if seen.insert(name).inserted { out.append(sp) }
            }
        }
        return out
    }

    /// 最初に出す行き先。会場（麻布台ヒルズ）から谷を越えて坂を下る六本木ヒルズが、
    /// 最短と日陰でいちばん差が出る（発表で見せるのはここ）。
    private var defaultDestination: Spot? {
        destinations.first { $0.name.contains("六本木ヒルズ") && !$0.name.contains("けやき") }
            ?? destinations.first
    }

    private var origin: CLLocationCoordinate2D {
        location.isReal ? location.coordinate : LocationProvider.venue
    }

    private var pairPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 行き先
            Menu {
                ForEach(destinations) { sp in
                    Button(sp.name) { destination = sp }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "mappin.and.ellipse").foregroundStyle(Theme.inkSecondary)
                    Text(destination?.name ?? "行き先を選ぶ")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote).foregroundStyle(Theme.inkSecondary)
                }
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(Theme.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel("行き先。いまは\(destination?.name ?? "未選択")")

            headlineBlock
            timeRow
        }
    }

    /// 売りの1行。**ここだけ大きく・高コントラストに**する（全体を拡大UIにはしない）。
    private var headlineBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if routeLoading && route == nil {
                Text("経路をしらべています…")
                    .font(.headline).foregroundStyle(Theme.inkSecondary)
            } else if let routeError {
                Text(routeError)
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let r = route {
                Text(headlineText(r))
                    .font(.system(size: 30, weight: .heavy))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Theme.routeBlue)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(headlineText(r))
                if let sp = r.shortest {
                    legLine("最短", sp, dashed: true)
                }
                if let sh = r.shady {
                    legLine("日陰", sh, dashed: false)
                }
            } else {
                Text("行き先を選ぶと、最短ルートと日陰ルートを比べます。")
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    private func headlineText(_ r: RouteAPI.Response) -> String {
        if r.daylight == false { return "いまは夜間です（日なたはありません）" }
        // サーバが作った1行をそのまま出す（言い換えない）
        return r.comparison?.headline ?? "同じ道です（すでに日陰が最短）"
    }

    private func legLine(_ label: String, _ leg: RouteAPI.Leg, dashed: Bool) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(dashed ? Color(white: 0.42) : Theme.routeBlue)
                .frame(width: 18, height: dashed ? 2 : 5)
                .clipShape(Capsule())
            Text("\(label) \(String(format: "%.1f", leg.minutes))分 / 日陰\(Int(((leg.shade_ratio ?? 0) * 100).rounded()))%")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label)ルートは\(String(format: "%.1f", leg.minutes))分、日陰は\(Int(((leg.shade_ratio ?? 0) * 100).rounded()))パーセント")
    }

    /// 連打しないよう、少し置いてから1回だけ取りに行く。
    private func requestRoute() {
        guard mode == .pair, let dest = destination else { return }
        routeTask?.cancel()
        let from = origin
        let at = Self.date(for: hour)
        routeTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            routeLoading = true
            defer { routeLoading = false }
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let r = try await RouteAPI.fetch(from: from, to: dest.coordinate, at: at)
                if Task.isCancelled { return }
                route = r
                routeError = nil
                Perf.log(String(format: "2点間の経路 %.0fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000))
            } catch {
                if Task.isCancelled { return }
                routeError = (error as? LocalizedError)?.errorDescription
                    ?? "経路を取りに行けませんでした"
            }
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
            Slider(value: $hour, in: 5...19, step: 0.25) { editing in
                // WAF が 60秒・同一IPあたり約100リクエストで効く。
                // ドラッグ中は投げず、離した時だけ1回取りに行く。
                if !editing {
                    if mode == .pair { requestRoute() } else { scheduleFetch() }
                }
            }
                .tint(Color(white: 0.45))
                .accessibilityLabel("時刻")
                .accessibilityValue(timeLabel)
                .accessibilityHint("動かすと建物の影が動きます。指を離すと最新の実測を取りに行きます")
            Text("「日陰」は直達日射が少ないこと。雲の影響も含みます。")
                .font(.caption)
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityLabel("この画面の日陰は、直達日射が少ないという意味です。雲の影響も含みます")
            Text("© OpenStreetMap contributors（ODbL）／PLATEAU 2022 東京23区（加工済み）／LINKS:POWER of DATA x DATA 2026ハッカソンイベント")
                .font(.caption2)
                .foregroundStyle(Color(white: 0.45))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
    }

    private var timeLabel: String {
        let h = Int(hour), m = Int((hour - Double(h)) * 60)
        return String(format: "%d:%02d", h, m)
    }

    /// API が返した太陽高度を優先し、無ければ手元の計算値。
    private var sunAltitude: Double { apiSun?.elevation_deg ?? shadowModel.field?.sun.altitudeDeg ?? 0 }

    private var sunLabel: String {
        if sunAltitude <= 0 { return "夜間（太陽は地平線の下）" }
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
        let shade: String
        if let notice = shadeNotice {
            shade = notice                       // 0% と出さない
        } else if sunAltitude <= 0 {
            shade = "夜間（\(timeLabel)）"
        } else if isLowSun {
            shade = "日没前後でどこも日陰（\(timeLabel)）"
        } else if shadeRatio(c) == nil {
            shade = "このデータでは比べられませんでした"
        } else {
            shade = "日陰率 \(Fmt.percent(shadeRatio(c)))（\(timeLabel)）"
        }
        return head + shade + "・" + tier.label
    }

    private func shadeSpeech(_ c: Course) -> String {
        if let notice = shadeNotice { return notice }
        if sunAltitude <= 0 { return "\(timeLabel)は夜間です" }
        if isLowSun { return "\(timeLabel)は日没前後で、どこも日陰です" }
        guard shadeRatio(c) != nil else { return "このデータでは比べられませんでした" }
        var t = "\(timeLabel)時点の日陰率\(Fmt.percent(shadeRatio(c)))"
        if let center = c.shade_ratio_centerline_now {
            t += "。道の中心だけで見ると\(Fmt.percent(center))"
        }
        return t
    }

    // MARK: - API

    /// 連打しないよう、少し置いてから1回だけ取りに行く。
    private func scheduleFetch() {
        fetchTask?.cancel()
        fetchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            await refreshData()
        }
    }

    /// 二段構え（崩さない）:
    /// 1. チームの Regional API（端末にクライアント証明書がある時だけ）
    /// 2. AWS Lambda
    /// 3. 同梱 courses.json（何もしない＝すでに描けている）
    private func refreshData() async {
        if await refreshFromRegional() { return }
        await fetchFromLambda()
    }

    /// 第一候補。証明書が無ければ叩きに行かずに false。
    private func refreshFromRegional() async -> Bool {
        guard RegionalAPI.isEnrolled else { return false }
        guard let base = course.flatMap({ c in repo.courses.first { $0.id == c.id } }) ?? course else {
            return false
        }
        let slot = RegionalAPI.slotString(for: Self.date(for: hour))
        do {
            let plan = try await RegionalPlanner.plan(course: base, slot: slot)
            course = base.overlayingRegional(plan)
            shadeNotice = plan.comparable ? nil : plan.notComparableReason
            if let e = plan.sunElevationDeg {
                apiSun = CoursesResponse.Sun(elevation_deg: e, azimuth_deg: 0, daylight: plan.daylight)
            }
            tier = .regional
            isLive = true
            return true
        } catch {
            print("[RegionalAPI] 第一候補に届きません。AWS に落とします: \(error)")
            return false
        }
    }

    /// 第二候補。
    private func fetchFromLambda() async {
        let at = Self.date(for: hour)
        let here = location.coordinate
        guard let resp = await repo.refreshFromAPI(lat: here.latitude, lon: here.longitude, at: at) else {
            isLive = false
            tier = .bundled
            shadeNotice = nil
            return
        }
        apiSun = resp.sun
        isLive = true
        tier = .lambda
        shadeNotice = nil
        if let id = course?.id, let fresh = repo.courses.first(where: { $0.id == id }) {
            course = fresh
        }
    }

    // MARK: - 動き

    private func pickCourse() {
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { Perf.log(String(format: "コース提案 %.1fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)) }
        let ranked = repo.rankedCourses(nearestTo: location.coordinate.latitude,
                                        longitude: location.coordinate.longitude)
        guard !ranked.isEmpty else { return }
        // 近い順の上位3本のうち、いまの時刻でいちばん日陰の多いものを選ぶ。
        // 同じボタンをもう一度押したら次の候補に送る。
        let pool = Array(ranked.prefix(3))
        if let current = course, let idx = pool.firstIndex(of: current) {
            course = pool[(idx + 1) % pool.count]
        } else {
            let f = shadowModel.field
            func score(_ c: Course) -> Double {
                if let v = c.shade_ratio_now { return v }
                if let f, let v = ShadowEngine.shadeRatio(course: c, field: f) { return v }
                return c.shade_ratio ?? 0
            }
            course = pool.max { score($0) < score($1) } ?? pool[0]
        }
        selectedSpot = 0
        shadeNotice = nil
    }

    /// 時刻スライダーを端から端まで（5:00→19:00・0.25 刻み・57 段）動かしたときの
    /// 1 段ぶんの計算時間を測る（`-benchslider`）。
    private func benchSlider() {
        guard let store = repo.buildingStore else { return }
        let center = location.coordinate
        let rect = MKMapRect(region: MKCoordinateRegion(
            center: .init(latitude: 35.6626, longitude: 139.7414),
            latitudinalMeters: 1400, longitudinalMeters: 1400))
        let c0 = repo.courses.first
        var shadowMs: [Double] = [], ratioMs: [Double] = []
        var maxBuildings = 0
        var h = 5.0
        while h <= 19.0001 {
            let d = Self.date(for: h)
            let t0 = CFAbsoluteTimeGetCurrent()
            let f = ShadowEngine.field(store: store, visible: rect, date: d,
                                       latitude: center.latitude, longitude: center.longitude)
            shadowMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            maxBuildings = max(maxBuildings, f.buildingCount)
            if c0 != nil {
                // 「コース提案」ボタンは手元の4本を同じ影で比べる。その1回ぶん。
                let t1 = CFAbsoluteTimeGetCurrent()
                for c in repo.courses { _ = ShadowEngine.shadeRatio(course: c, field: f) }
                ratioMs.append((CFAbsoluteTimeGetCurrent() - t1) * 1000)
            }
            h += 0.25
        }
        Perf.log(Self.stat("スライダー1段の影計算", shadowMs) + " / 最大\(maxBuildings)棟")
        Perf.log(Self.stat("コース4本の日陰率（＝コース提案1回）", ratioMs))
    }

    static func stat(_ label: String, _ v: [Double]) -> String {
        guard !v.isEmpty else { return label + " 計測なし" }
        let s = v.sorted()
        return String(format: "%@ n=%d min %.1fms med %.1fms max %.1fms 合計 %.0fms",
                      label, v.count, s[0], s[s.count/2], s[s.count-1], v.reduce(0, +))
    }

    /// 影を作り直すよう頼む（実際に走るのは ShadowModel の列が空いた時だけ）。
    private func requestShadows() {
        var rect = visibleRect
        if rect.isNull || rect.width <= 0 {
            // 地図から範囲が来る前（起動直後の1回）。最初に出す画角と同じ 1.4km 四方。
            rect = MKMapRect(region: MKCoordinateRegion(
                center: .init(latitude: 35.6626, longitude: 139.7414),
                latitudinalMeters: 1400, longitudinalMeters: 1400))
        }
        shadowModel.request(rect: rect, date: Self.date(for: hour), center: location.coordinate)
    }

    private func recomputeRatio() async {
        guard let course, let f = shadowModel.field else { liveShadeRatio = nil; return }
        liveShadeRatio = await Task.detached(priority: .utility) {
            ShadowEngine.shadeRatio(course: course, field: f)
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
