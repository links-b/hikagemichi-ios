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
    @State private var apiSun: SunInfo? = nil
    @State private var isLive = false
    @State private var fetchTask: Task<Void, Never>? = nil
    @State private var tier: DataTier = .onDevice
    /// 「比べられませんでした」の1行（0% と出さないため）
    @State private var shadeNotice: String? = nil

    // --- 2点間（最短 vs 日陰）---
    @State private var mode: Mode = .pair
    @State private var comparison: RouteComparison? = nil
    @State private var routeError: String? = nil
    @State private var routeLoading = false
    @State private var destination: PlaceHit? = nil
    /// 出発地を現在地から変えた時だけ入る（既定は現在地）
    @State private var originOverride: PlaceHit? = nil
    /// 検索シートがどちらの欄から開かれたか
    @State private var searchTarget: SearchTarget = .destination
    @State private var routeTask: Task<Void, Never>? = nil
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var routeMs: Double? = nil

    // --- 散歩（explore）---
    @State private var exploreDistance: Double = 1500
    @State private var exploreMode: RegionalAPI.ExploreMode = .loop
    @State private var exploreResult: ExploreResult? = nil
    @State private var exploreLoading = false

    /// 画面の切り替え。発表では「2点間」を先に見せる。
    enum Mode: String, CaseIterable, Identifiable {
        case pair, course, view3d
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pair:   return "2点間"
            case .course: return "散歩"
            case .view3d: return "3D"
            }
        }
        /// 読み上げはアイコンだけだと伝わらないので、何の画面かを言う
        var a11yLabel: String {
            switch self {
            case .pair:   return "2点間のルート"
            case .course: return "散歩コース"
            case .view3d: return "3D表示"
            }
        }
    }

    /// 検索シートの行き先。出発地も同じ検索で選ぶ
    enum SearchTarget { case origin, destination }

    /// どこのデータで描いているか。1=チームの本番API、2=端末の中だけ
    enum DataTier: String {
        case regional, onDevice
        var label: String {
            switch self {
            case .regional: return "チームAPI"
            case .onDevice: return "端末のデータ"
            }
        }
    }

    private let repo = CourseRepository.shared

    var body: some View {
        ZStack(alignment: .top) {
            if mode == .view3d {
                // 建物を高さぶん立ち上げて、本物の太陽の向きで影を落とす画面
                Scene3DView(route: Scene3DRoute.from(course: course, route: comparison))
                    .ignoresSafeArea()
            } else {
            MapScreen(course: mode == .course ? course : nil, field: shadowModel.field,
                      spots: mode == .course ? (course?.spots ?? []) : [],
                      comparison: mode == .pair ? comparison : nil,
                      selectedIndex: $selectedSpot,
                      onVisibleRectChange: { rect in
                          visibleRect = rect
                          requestShadows()
                      })
                .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                ModeRail(mode: $mode)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                bottomPanel
            }
        }
        .background(Theme.surface)
        .sheet(isPresented: $showCredits) { CreditsView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showSearch) {
            DestinationSearchView(near: origin,
                                  isOrigin: searchTarget == .origin,
                                  onUseCurrent: { originOverride = nil }) { hit in
                switch searchTarget {
                case .destination: destination = hit
                case .origin:      originOverride = hit
                }
            }
        }
        .task {
            location.start()
            Perf.log(String(format: "起動→UI が出るまで %.0fms", (CFAbsoluteTimeGetCurrent() - Launch.start) * 1000))
            requestShadows()
            // デモ・スクリーンショット用: 起動直後にコースを1本選んだ状態にする
            if ProcessInfo.processInfo.arguments.contains("-autocourse") { pickCourse() }
            if ProcessInfo.processInfo.arguments.contains("-benchslider") { benchSlider() }
            // スクリーンショット用: 起動時の画面を指定する（-mode course / -mode 3d）
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-mode"), i + 1 < args.count {
                switch args[i + 1] {
                case "course": mode = .course
                case "3d":     mode = .view3d
                default:       break
                }
            }
            let audit = repo.auditPhotos()
            Perf.log("同梱の写真 \(audit.found)/\(audit.found + audit.missing.count) 枚"
                     + (audit.missing.isEmpty ? "（そろっています）" : "・足りない: \(audit.missing)"))
            if ProcessInfo.processInfo.arguments.contains("-benchroute") { benchRoute() }
            if ProcessInfo.processInfo.arguments.contains("-probeapi") {
                Task { await RegionalAPI.probeAll() }
            }
            requestRoute()
            await refreshData()
        }
        .onChange(of: destination?.id) { _, _ in requestRoute() }
        .onChange(of: originOverride?.id) { _, _ in requestRoute() }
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
            HStack(alignment: .top, spacing: 10) {
                locationCard
                utilityButtons
            }
            courseBadgeRow
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    /// 画面のいちばん上。**モードで中身が変わる**。
    /// 2点間＝出発（既定は現在地・タップで変えられる）＋行き先の検索。
    /// 散歩＝現在地の1行だけ（出発は現在地で固定）。3D＝出さない。
    @ViewBuilder
    private var locationCard: some View {
        switch mode {
        case .pair:
            VStack(spacing: 0) {
                fieldRow(icon: "smallcircle.filled.circle",
                         text: originName,
                         placeholder: false,
                         a11y: "出発地。いまは\(originName)",
                         hint: "タップすると出発地を変えられます") {
                    searchTarget = .origin
                    showSearch = true
                }
                Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 38)
                fieldRow(icon: "magnifyingglass",
                         text: destination?.name ?? "行き先を検索",
                         placeholder: destination == nil,
                         a11y: destination == nil ? "行き先を検索" : "行き先。いまは\(destination!.name)",
                         hint: "施設や店の名前で行き先を探します") {
                    searchTarget = .destination
                    showSearch = true
                }
            }
            .background(Theme.surface.opacity(0.98))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
        case .course:
            HStack(spacing: 10) {
                Image(systemName: "smallcircle.filled.circle")
                    .font(.body).foregroundStyle(Theme.routeBlue).frame(width: 22)
                Text("現在地から")
                    .font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(minHeight: 48)
            .background(Theme.surface.opacity(0.98))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("散歩は現在地から作ります")
        case .view3d:
            Spacer(minLength: 0)
        }
    }

    private var originName: String { originOverride?.name ?? "現在地" }

    private func fieldRow(icon: String, text: String, placeholder: Bool,
                          a11y: String, hint: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(placeholder ? Theme.inkSecondary : Theme.routeBlue)
                    .frame(width: 22)
                Text(text)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(placeholder ? Theme.inkSecondary : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
            .padding(.horizontal, 12).frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(a11y)
        .accessibilityHint(hint)
    }

    private var utilityButtons: some View {
        VStack(spacing: 8) {
            Button { showSettings = true } label: { utilityIcon("gearshape") }
                .accessibilityLabel("設定")
            Button { showCredits = true } label: { utilityIcon("info.circle") }
                .accessibilityLabel("出典とクレジット")
        }
    }

    private func utilityIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title3)
            .foregroundStyle(Theme.ink)
            .frame(width: 44, height: 44)
            .background(Theme.surface.opacity(0.96))
            .clipShape(Circle())
            .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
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
                    explorePanel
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

    /// 出発地。既定は現在地。上の欄で選び直した時だけそちらを使う。
    private var origin: CLLocationCoordinate2D {
        if let o = originOverride { return o.coordinate }
        return location.isReal ? location.coordinate : LocationProvider.venue
    }

    private var pairPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            headlineBlock
            timeRow
        }
    }

    // MARK: - 散歩（explore）

    /// 距離と形（片道／一周）を決めて散歩を作る。第一候補は本番 API の
    /// `/v1/routes/walking/explore`。**相手側はまだ実装中なので、失敗したら
    /// 同梱のコース4本に黙って落ちる**（落ちたことだけ隅に出す）。
    private var explorePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("距離")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.inkSecondary)
                Text("\(Int(exploreDistance))m")
                    .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(Theme.ink)
                Spacer()
                Picker("形", selection: $exploreMode) {
                    ForEach(RegionalAPI.ExploreMode.allCases) { m in Text(m.label).tag(m) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .accessibilityLabel("散歩の形")
            }
            Slider(value: $exploreDistance, in: 300...5000, step: 100)
                .tint(Color(white: 0.45))
                .accessibilityLabel("散歩の距離")
                .accessibilityValue("\(Int(exploreDistance))メートル")
            Button {
                requestExplore()
            } label: {
                HStack(spacing: 8) {
                    if exploreLoading { ProgressView().controlSize(.mini) }
                    Text("この距離で散歩を作る")
                        .font(.body.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .foregroundStyle(Theme.ink)
                .background(Theme.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("この距離で散歩を作る")
            .accessibilityHint("指定した距離に合う散歩の経路を作ります")
            if let e = exploreResult {
                Text(exploreLine(e))
                    .font(.caption).foregroundStyle(Color(white: 0.45))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(exploreLine(e))
            }
        }
    }

    /// 作った散歩の1行。**使う人に関係のある距離と時間だけ**を出す。
    /// seed や行き先の選び方のような中の都合は `-diag` の時だけ。
    private func exploreLine(_ e: ExploreResult) -> String {
        var parts: [String] = []
        if let d = e.distanceM { parts.append(Fmt.meters(d)) }
        if let m = e.minutes { parts.append(String(format: "%.0f分", m)) }
        if let n = e.note { parts.append(n) }
        if Diagnostics.on {
            parts.insert(e.source.label, at: 0)
            if let s = e.seed { parts.append("seed \(s)") }
            if let sel = e.destinationSelection { parts.append("行き先 " + sel) }
        }
        return parts.joined(separator: "・")
    }

    private func requestExplore() {
        guard !exploreLoading else { return }
        exploreLoading = true
        let from = origin
        let dist = Int(exploreDistance)
        let m = exploreMode
        Task {
            defer { exploreLoading = false }
            let t0 = CFAbsoluteTimeGetCurrent()
            let r = await Explorer.explore(from: from, distanceM: dist, mode: m, seed: nil) {
                // 落ちる先: 近い順の上位から、まだ出していないコース
                let ranked = repo.rankedCourses(nearestTo: from.latitude, longitude: from.longitude)
                if let cur = course, let i = ranked.firstIndex(of: cur), ranked.count > 1 {
                    return ranked[(i + 1) % ranked.count]
                }
                return ranked.first
            }
            exploreResult = r
            if r.source == .regional, r.coordinates.count >= 2 {
                course = Self.courseFromExplore(r)
                shadeNotice = nil
                selectedSpot = 0
            } else if let c = r.course {
                course = c
                selectedSpot = 0
            }
            Perf.log(String(format: "散歩を作る（%@）%.0fms", r.source.rawValue,
                            (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        }
    }

    /// explore の結果を、地図とカードがそのまま扱える `Course` の形にする。
    /// スポットは返ってきた landmarks（最大6件）から作る。無ければ発着だけ。
    private static func courseFromExplore(_ e: ExploreResult) -> Course {
        let coords = e.coordinates
        var spots: [Spot] = []
        if let first = coords.first {
            spots.append(Spot(name: "スタート", lat: first.latitude, lon: first.longitude,
                              photo: nil, note: nil, arrive_min: 0, shaded_at_13: nil))
        }
        for l in e.landmarks.prefix(6) {
            guard let c = l.coordinate2D, let n = l.name else { continue }
            spots.append(Spot(name: n, lat: c.latitude, lon: c.longitude, photo: nil,
                              note: l.category, arrive_min: nil, shaded_at_13: nil))
        }
        if let last = coords.last, e.mode == .loop || spots.count < 2 {
            spots.append(Spot(name: e.mode == .loop ? "ゴール（発着点）" : "ゴール",
                              lat: last.latitude, lon: last.longitude,
                              photo: nil, note: nil, arrive_min: nil, shaded_at_13: nil))
        }
        return Course(id: "explore-\(e.seed.map(String.init) ?? "x")-\(Int(e.distanceM ?? 0))",
                      name: e.mode == .loop ? "ぐるっと一周の散歩" : "片道の散歩",
                      summary: "チームAPIが作った散歩（\(e.mode.label)）",
                      distance_m: Int(e.distanceM ?? 0),
                      duration_min: max(1, Int((e.durationS ?? 0) / 60)),
                      shade_ratio: nil,
                      polyline: coords.map { [$0.latitude, $0.longitude] },
                      spots: spots,
                      shade_ratio_now: nil, shade_ratio_centerline_now: nil,
                      shade_points: nil, distance_from_you_m: nil, rank: nil)
    }

    /// 売りの1行。**ここだけ大きく・高コントラストに**する（全体を拡大UIにはしない）。
    /// 文字はサーバが出した物をそのまま出す（言い換えない）。
    private var headlineBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if routeLoading && comparison == nil {
                Text("経路をしらべています…")
                    .font(.headline).foregroundStyle(Theme.inkSecondary)
            } else if let routeError {
                Text(routeError)
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let r = comparison {
                Text(r.headline)
                    .font(.system(size: 30, weight: .heavy))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Theme.routeBlue)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(r.headline)
                if let sp = r.shortest { legLine("最短", sp, dashed: true) }
                if let sh = r.shade { legLine("日陰", sh, dashed: false) }
                if let note = r.note {
                    Text(note)
                        .font(.footnote).foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if Diagnostics.on {
                    environmentLines(r)
                    sourceLine(r)
                }
            } else {
                Text("上の欄で行き先を選ぶと、最短ルートと日陰ルートを比べます。")
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    /// **`-diag` を付けて起動した時だけ**出す開発用の行。`selection_state` と
    /// `objectives_compared` と数字を**そのまま**出す（作れない数字は「不明」。でっち上げない）。
    /// 既定で隠すのは、slot（30分ごとの計算）のような中の都合を使う人に見せないため。
    @ViewBuilder
    private func environmentLines(_ r: RouteComparison) -> some View {
        if let env = r.environment {
            VStack(alignment: .leading, spacing: 2) {
                Text(envSummary(env))
                    .font(.caption).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(envNumbers(env))
                    .font(.caption.monospacedDigit()).foregroundStyle(Color(white: 0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func envSummary(_ env: RegionalAPI.RouteEnvironment) -> String {
        var t = "判定 " + (env.selection_state ?? "不明")
        if let o = env.objectives_compared, !o.isEmpty { t += "（" + o.joined(separator: "+") + "）" }
        else { t += "（比べた目的なし）" }
        if let s = env.slot_utc { t += "・slot " + s }
        if let e = env.sun_elevation_deg { t += String(format: "・太陽高度 %.1f°", e) }
        if env.candidate_search_limited == true { t += "・探索は打ち切り" }
        return t
    }

    /// 数字が無い所は 0 で埋めず「不明」と書く。
    private func envNumbers(_ env: RegionalAPI.RouteEnvironment) -> String {
        func f(_ v: Double?, _ fmt: String) -> String { v.map { String(format: fmt, $0) } ?? "不明" }
        let m = env.metrics
        return "直達日射 平均 " + f(m?.mean_direct_solar_w_m2, "%.0f W/m²")
            + "・相対UV " + f(m?.uvPercent, "%.0f%%")
            + "・鉛直風 " + f(m?.absWind, "%.0f mm/s")
            + "・被覆 " + f(m?.solarCoverage.map { $0 * 100 }, "%.0f%%")
            + "・点 " + (m?.sample_count.map(String.init) ?? "不明")
    }

    /// どの経路で取れたか（デモ中にどこを使っているかが分かるように、隅に小さく）
    private func sourceLine(_ r: RouteComparison) -> some View {
        HStack(spacing: 4) {
            Image(systemName: r.source == .regional ? "checkmark.seal" : "externaldrive.connected.to.line.below")
                .font(.caption2)
            Text(r.source.label + (routeMs.map { String(format: " / %.0fms", $0) } ?? ""))
                .font(.caption2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(white: 0.45))
        .accessibilityLabel("この経路の出どころは" + r.source.label)
    }

    private func legLine(_ label: String, _ leg: RouteComparison.Leg, dashed: Bool) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(dashed ? Color(white: 0.42) : Theme.routeBlue)
                .frame(width: 18, height: dashed ? 2 : 5)
                .clipShape(Capsule())
            Text("\(label) \(legText(leg))")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label)ルートは\(legText(leg))")
    }

    /// 分は小数1桁、日陰の割合は**取れている時だけ**。無ければ「日陰 不明」。
    private func legText(_ leg: RouteComparison.Leg) -> String {
        let minutes = leg.minutes.map { String(format: "%.1f分", $0) } ?? "所要不明"
        let shade = leg.lowDirectSunFraction.map { "日陰\(Int(($0 * 100).rounded()))%" } ?? "日陰 不明"
        let dist = leg.distanceM.map { " / " + Fmt.meters($0) } ?? ""
        return minutes + dist + " / " + shade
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
            let r = await RouteCompare.compare(from: from, to: dest.coordinate, at: at)
            if Task.isCancelled { return }
            routeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            comparison = r
            routeError = (r.shortest == nil && r.shade == nil) ? r.note : nil
            Perf.log(String(format: "2点間の経路（%@）%.0fms", r.source.rawValue, routeMs ?? 0))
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

    /// 太陽高度は **API の `environment.sun_elevation_deg`** を使う。
    /// 端末の天文計算（`SolarPosition`）は地図に描く影の見た目だけに使い、数字には出さない。
    private var sunAltitude: Double {
        comparison?.environment?.sun_elevation_deg
            ?? apiSun?.elevation_deg
            ?? shadowModel.field?.sun.altitudeDeg ?? 0
    }

    private var sunLabel: String {
        if sunAltitude <= 0 { return "夜間（太陽は地平線の下）" }
        if sunAltitude <= 3 { return "太陽が低く、影が長すぎます" }
        return "太陽高度 \(Int(sunAltitude.rounded()))°"
    }

    /// API が出した実測値 → 同梱データの基準値。**端末では計算しない**
    /// （2026-11-29 に経路と日陰の計算は API に寄せた）。
    private func shadeRatio(_ c: Course) -> Double? {
        c.shade_ratio_now ?? c.shade_ratio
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
    /// 二段構え（自前AWSの段は 2026-11-29 に閉じた）:
    /// 1. チームの Regional API（端末にクライアント証明書がある時だけ）
    /// 2. 端末の中だけ（同梱 courses.json ＋ 同梱 PLATEAU の影。**取りに行く先は無い**）
    private func refreshData() async {
        if RegionalAPI.isEnrolled, await refreshFromRegional() { return }
        tier = .onDevice
        isLive = false
        shadeNotice = nil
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
                apiSun = SunInfo(elevation_deg: e, azimuth_deg: 0, daylight: plan.daylight)
            }
            tier = .regional
            isLive = true
            return true
        } catch {
            print("[RegionalAPI] 第一候補に届きません。端末のデータで続けます: \(error)")
            return false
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

    /// 経路（最短＋日陰）を何本か引いて実測する（`-benchroute`）。
    /// **API を連打するので、デモの前には走らせない**（429 request_budget_exhausted）。
    private func benchRoute() {
        let from = LocationProvider.venue
        let targets: [(String, CLLocationCoordinate2D)] = [
            ("六本木ヒルズ", .init(latitude: 35.660452, longitude: 139.729282)),
            ("東京タワー", .init(latitude: 35.658581, longitude: 139.745433)),
            ("麻布十番駅", .init(latitude: 35.654894, longitude: 139.736916)),
            ("虎ノ門ヒルズ", .init(latitude: 35.667469, longitude: 139.747765)),
        ]
        Task.detached(priority: .userInitiated) {
            // 1本目は影を焼くぶんが乗る。2本目以降は影を使い回す（同じ時刻・近い範囲）
            var all: [Double] = []
            for (name, to) in targets {
                let t0 = CFAbsoluteTimeGetCurrent()
                let r = await RouteCompare.compare(from: from, to: to, at: Self.date(for: 13))
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                all.append(ms)
                Perf.log(String(format: "経路「%@」%.0fms → %@ / 最短 %@ / 日陰 %@",
                                name, ms, r.headline,
                                r.shortest?.distanceM.map { Fmt.meters($0) } ?? "—",
                                r.shade?.distanceM.map { Fmt.meters($0) } ?? "—"))
            }
            Perf.log(Self.stat("ルート検索（チームAPI）", all))
        }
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
