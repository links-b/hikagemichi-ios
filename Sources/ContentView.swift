import SwiftUI
import MapKit
import CoreLocation

struct ContentView: View {
    @StateObject private var location = LocationProvider()
    @State private var mode: Mode = .pair
    @State private var lastRouteMode: Mode = .pair
    @State private var apiRevision = RegionalAPI.configurationRevision
    @State private var showCredits = false
    @State private var showSettings = false
    @State private var incomingP12: URL?
    @State private var searchTarget: SearchTarget?
    @State private var start: PlaceHit?
    @State private var destination: PlaceHit?
    @State private var snapshots: [String] = []
    @State private var slot: String?
    @State private var snapshotError: String?
    @State private var mapCatalog: RegionalAPI.OSMCatalog?
    @State private var basemapError: String?
    @State private var solarOverlay: RegionalSolarOverlay?
    @State private var solarWindow: RegionalSolarOverlay.Window?
    @State private var solarStatus: String?
    @State private var showsGroundTextures = true
    @State private var groundViewport: RegionalGroundTexture.Viewport?
    @State private var groundTextures: [RegionalGroundTexture] = []
    @State private var groundStatus: String?
    @State private var comparison: RouteComparison?
    @State private var routeError: String?
    @State private var routeLoading = false
    @State private var course: Course?
    @State private var selectedSpot = 0
    @State private var showingSpot = false
    @State private var exploreDistance: Double = 1500
    @State private var exploreMode: RegionalAPI.ExploreMode = .loop
    @State private var exploreTask: Task<Void, Never>?
    @State private var exploreError: String?
    @State private var exploreLoading = false
    @State private var exploreJobStatus: RegionalAPI.ExploreJobStatus?

    enum Mode: String, CaseIterable, Identifiable {
        case pair, course, view3d
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pair: return "2点間"
            case .course: return "散歩"
            case .view3d: return "3D"
            }
        }
        var a11yLabel: String {
            switch self {
            case .pair: return "2点間のルート"
            case .course: return "散歩コース"
            case .view3d: return "3D表示"
            }
        }
    }

    private enum SearchTarget: String, Identifiable {
        case start, destination
        var id: String { rawValue }
        var title: String { self == .start ? "出発地を探す" : "行き先を探す" }
    }

    private struct SolarRequest: Hashable {
        let revision: UUID
        let slot: String
        let window: RegionalSolarOverlay.Window
    }

    private struct GroundRequest: Hashable {
        let revision: UUID
        let viewport: RegionalGroundTexture.Viewport
    }

    private var groundRequest: GroundRequest? {
        guard mode != .view3d, showsGroundTextures, !showSettings, !showCredits,
              let groundViewport else { return nil }
        return GroundRequest(revision: apiRevision, viewport: groundViewport)
    }

    private var origin: CLLocationCoordinate2D? { start?.coordinate ?? location.coordinate }
    private var originKey: String? { origin.map { "\($0.latitude),\($0.longitude)" } }
    private var routeRequest: String? {
        guard mode == .pair, let originKey, let destination, let slot else { return nil }
        return "\(apiRevision)|\(originKey)|\(destination.id)|\(slot)"
    }

    private var solarRequest: SolarRequest? {
        guard mode != .view3d, !showsGroundTextures, let slot, let solarWindow else { return nil }
        return SolarRequest(revision: apiRevision, slot: slot, window: solarWindow)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if mode == .view3d {
                Scene3DView(route: Scene3DRoute.from(
                    course: lastRouteMode == .course ? course : nil,
                    route: lastRouteMode == .pair ? comparison : nil
                ), modeSelection: $mode)
                .id(apiRevision)
            } else {
                MapScreen(course: mode == .course ? course : nil,
                          field: showsGroundTextures ? nil : solarOverlay,
                          groundTextures: showsGroundTextures ? groundTextures : [],
                          catalog: mapCatalog,
                          comparison: mode == .pair ? comparison : nil,
                          selectedIndex: $selectedSpot,
                          onSpotSelected: { showingSpot = true },
                          onVisibleRectChange: { rect in
                              solarWindow = RegionalSolarOverlay.Window(rect: rect)
                              groundViewport = RegionalGroundTexture.Viewport(rect: rect)
                          },
                          onBasemapError: { basemapError = RegionalAPI.message(for: $0) })
                    .id(apiRevision)
                    .ignoresSafeArea()
            }
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if mode != .view3d {
                    ModeRail(mode: $mode)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    bottomPanel
                }
            }
        }
        .background(Theme.surface)
        .sheet(isPresented: $showCredits) { CreditsView() }
        .sheet(isPresented: $showSettings, onDismiss: settingsDismissed) {
            SettingsView(incomingP12: incomingP12)
        }
        .onOpenURL { url in
            guard url.isFileURL, ["p12", "pfx"].contains(url.pathExtension.lowercased()) else { return }
            incomingP12 = url
            showSettings = true
        }
        .fullScreenCover(isPresented: $showingSpot) {
            if let course {
                SpotDetailView(course: course, index: $selectedSpot)
            }
        }
        .sheet(item: $searchTarget) { target in
            DestinationSearchView(near: origin, title: target.title,
                                  fieldLabel: target == .start ? "出発地の名前" : "行き先の名前",
                                  onUseCurrent: target == .start && start != nil && location.coordinate != nil
                                      ? { start = nil } : nil) { hit in
                if target == .start { start = hit } else { destination = hit }
            }
        }
        .task {
            location.start()
            if ProcessInfo.processInfo.arguments.contains("-probeapi") { await RegionalAPI.probeAll() }
        }
        .task(id: apiRevision) {
            async let environment: Void = loadSnapshots()
            async let basemap: Void = loadBasemap()
            _ = await (environment, basemap)
        }
        .task(id: routeRequest) { await loadRoute() }
        .task(id: solarRequest) { [request = solarRequest] in await loadSolar(request) }
        .task(id: groundRequest) { [request = groundRequest] in await loadGround(request) }
        .onChange(of: mode) { _, value in if value != .view3d { lastRouteMode = value } }
        .onChange(of: start?.id) { _, _ in clearExplore() }
        .onChange(of: exploreMode) { _, _ in clearExplore() }
        .onChange(of: exploreDistance) { _, _ in clearExplore() }
    }

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if mode == .view3d {
                    Spacer(minLength: 0)
                } else {
                    VStack(spacing: 0) {
                        locationRow(start?.name ?? (origin == nil ? "出発地を選ぶ" : "現在地"),
                                    icon: "location", label: "出発地を選ぶ", target: .start)
                        if mode == .pair {
                            Divider().padding(.leading, 44)
                            locationRow(destination?.name ?? "行き先を検索",
                                        icon: "magnifyingglass", label: "行き先を検索", target: .destination)
                        }
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
                }
                VStack(spacing: 8) {
                    mapButton("設定", icon: "gearshape") { showSettings = true }
                    mapButton("出典とクレジット", icon: "info.circle") { showCredits = true }
                }
            }
            if mode == .course, let course {
                VStack(alignment: .leading, spacing: 2) {
                    Text(course.name).font(.subheadline.bold())
                    Text(courseSummary(course)).font(.footnote)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func locationRow(_ text: String, icon: String, label: String, target: SearchTarget) -> some View {
        Button { searchTarget = target } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(Theme.routeBlue).frame(width: 20)
                Text(text).lineLimit(1).foregroundStyle(Theme.ink)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(text)
    }

    private func mapButton(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
        }
        .accessibilityLabel(label)
    }

    private var bottomPanel: some View {
        VStack(spacing: 8) {
            if mode == .course, let course {
                SpotCardsView(course: course, selectedIndex: $selectedSpot, onOpen: { showingSpot = true })
            }
            VStack(alignment: .leading, spacing: 8) {
                if mode == .pair { pairPanel } else { explorePanel }
                snapshotControl
                if let basemapError {
                    Text("地図を取得できません（\(basemapError)）").font(.caption2)
                }
                Text(mapCatalog?.attribution?.text ?? CreditsView.mapAttribution)
                    .font(.caption2)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Theme.surface.ignoresSafeArea(edges: .bottom))
        }
    }

    private var pairPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            if routeLoading {
                ProgressView("経路をしらべています…")
            } else if let routeError {
                Text(routeError).font(.footnote)
            } else if let comparison {
                Text(comparison.headline)
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.routeBlue, in: RoundedRectangle(cornerRadius: 9))
                if let shortest = comparison.shortest { legLine("最短", shortest, color: .gray) }
                if let shade = comparison.shade { legLine("日陰", shade, color: Theme.routeBlue) }
                if let note = comparison.note { Text(note).font(.footnote) }
                if Diagnostics.on, let environment = comparison.environment {
                    routeEnvironment(environment)
                }
                if Diagnostics.on {
                    Text("チームAPI")
                        .font(.caption2)
                        .accessibilityLabel("この経路の出どころはチームAPI")
                }
            }
        }
    }

    private func legLine(_ title: String, _ leg: RouteComparison.Leg, color: Color) -> some View {
        let time = leg.minutes.map { String(format: "%.1f分", $0) }
        let distance = leg.distanceM.map { Fmt.meters($0) }
        let shade = leg.lowDirectSunFraction.map { "日陰\(Fmt.percent($0))" }
        let details = [time, distance, shade ?? "日陰 不明"].compactMap { $0 }.joined(separator: " / ")
        return HStack(spacing: 6) {
            Rectangle().fill(color).frame(width: 16, height: 3)
            Text("\(title) \(details)").font(.subheadline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)ルートは\(details)")
    }

    private func routeEnvironment(_ environment: RegionalAPI.RouteEnvironment) -> some View {
        let solar = environment.metrics?.mean_direct_solar_w_m2.map { "直達日射 \($0.formatted(.number.precision(.fractionLength(0)))) W/m²" }
        let uv = environment.metrics?.uvPercent.map { "相対UV \($0.formatted(.number.precision(.fractionLength(0))))%" }
        let wind = environment.metrics?.absWind.map { "鉛直風 \($0.formatted(.number.precision(.fractionLength(0)))) mm/s" }
        let elevation = environment.sun_elevation_deg.map { "太陽高度 \($0.formatted(.number.precision(.fractionLength(1))))°" }
        return Text([elevation, solar, uv, wind].compactMap { $0 }.joined(separator: "・"))
            .font(.caption2)
            .foregroundStyle(Theme.inkSecondary)
    }

    private var explorePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("距離 \(Int(exploreDistance))m").font(.subheadline)
                Spacer()
                Picker("散歩の形", selection: $exploreMode) {
                    ForEach(RegionalAPI.ExploreMode.allCases) { entry in Text(entry.label).tag(entry) }
                }
                .pickerStyle(.segmented)
                .frame(width: 175)
                .accessibilityLabel("散歩の形")
            }
            Slider(value: $exploreDistance, in: 300...5000, step: 100)
                .accessibilityLabel("散歩の距離")
            if exploreLoading {
                HStack {
                    ProgressView(exploreJobStatus?.message ?? "散歩の経路を取得中…")
                    Spacer()
                    Button("キャンセル", action: clearExplore)
                }
            } else {
                Button("この距離で散歩を作る", action: requestExplore)
                    .buttonStyle(.borderedProminent)
            }
            if let exploreError { Text(exploreError).font(.footnote) }
        }
    }

    private var snapshotControl: some View {
        VStack(alignment: .leading, spacing: 3) {
            if Diagnostics.on, !snapshots.isEmpty {
                Picker("日射データの時刻", selection: $slot) {
                    ForEach(snapshots, id: \.self) { entry in
                        Text(RegionalAPI.slotLabel(entry)).tag(Optional(entry))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityLabel("日射データの時刻")
            } else if let snapshotError {
                Text("日射データを取得できません（\(snapshotError)）").font(.caption2)
            }
            Toggle("ベイク済み地面テクスチャ", isOn: $showsGroundTextures)
                .font(.caption)
                .controlSize(.small)
            if showsGroundTextures, let groundStatus {
                Text(groundStatus).font(.caption2)
            } else if !showsGroundTextures, let solarStatus, Diagnostics.on || solarOverlay == nil {
                Text(solarStatus).font(.caption2)
            }
        }
        .foregroundStyle(Theme.inkSecondary)
    }

    private func courseSummary(_ course: Course) -> String {
        let distance = course.distanceM.map { Fmt.meters($0) }
        let time = course.durationS.map { String(format: "%.1f分", $0 / 60) }
        return [distance, time, "チームAPI"].compactMap { $0 }.joined(separator: "・")
    }

    private func settingsDismissed() {
        incomingP12 = nil
        let revision = RegionalAPI.configurationRevision
        guard apiRevision != revision else { return }
        start = nil
        destination = nil
        comparison = nil
        routeError = nil
        routeLoading = false
        clearExplore()
        snapshots = []
        slot = nil
        snapshotError = nil
        mapCatalog = nil
        basemapError = nil
        solarOverlay = nil
        solarStatus = nil
        groundTextures = []
        groundStatus = nil
        apiRevision = revision
    }

    private func loadSnapshots() async {
        do {
            let published = try await RegionalAPI.snapshots().slots_utc
            try Task.checkCancellation()
            guard let latest = published.first else {
                throw RegionalAPI.Failure.unsupported("公開スロットがありません")
            }
            snapshots = published
            slot = latest
        } catch {
            if !Task.isCancelled { snapshotError = RegionalAPI.message(for: error) }
        }
    }

    private func loadBasemap() async {
        do {
            let catalog = try await RegionalAPI.osmTiles()
            try Task.checkCancellation()
            mapCatalog = catalog
        } catch {
            if !Task.isCancelled { basemapError = RegionalAPI.message(for: error) }
        }
    }

    private func loadSolar(_ request: SolarRequest?) async {
        solarOverlay = nil
        solarStatus = nil
        guard let request else { return }
        do {
            try await Task.sleep(for: .milliseconds(400))
            let layer = try await RegionalSolarOverlay.load(window: request.window, slot: request.slot)
            try Task.checkCancellation()
            solarOverlay = layer
            solarStatus = "着色: AWS の直達日射が 50 W/m² 以下（地図中心付近）"
        } catch {
            if !Task.isCancelled { solarStatus = "日射レイヤーを表示できません（\(RegionalAPI.message(for: error))）" }
        }
    }

    private func loadGround(_ request: GroundRequest?) async {
        guard !Task.isCancelled else { return }
        guard let request else {
            if !showsGroundTextures || mode == .view3d || groundViewport == nil {
                groundStatus = nil
                groundTextures = []
            }
            return
        }
        groundTextures.removeAll { !$0.boundingMapRect.intersects(request.viewport.rect) }
        groundStatus = "地面テクスチャの公開データを確認中…"
        do {
            try await Task.sleep(for: .milliseconds(350))
            guard let slot = try await RegionalAPI.lightingSlots().slots_utc.first else {
                throw RegionalAPI.Failure.unsupported("公開された照明スロットがありません")
            }
            if try await loadGroundTiles(slot: slot, request: request, revalidate: true) {
                _ = try await loadGroundTiles(slot: slot, request: request, revalidate: false)
            }
        } catch {
            if !Task.isCancelled {
                groundTextures = []
                groundStatus = "地面テクスチャを取得できません（\(RegionalAPI.message(for: error))）"
            }
        }
    }

    /// 版が公開中に入れ替わった時だけ、同じスロットの目録を取り直す。
    private func loadGroundTiles(slot: String, request: GroundRequest,
                                 revalidate: Bool) async throws -> Bool {
        let assets = try await RegionalGroundTexture.catalog(slot: slot, viewport: request.viewport)
        try Task.checkCancellation()
        guard !assets.isEmpty else {
            throw RegionalAPI.Failure.unsupported("表示範囲に地面テクスチャはありません")
        }
        let keys = Set(assets.map(\.key))
        let images = Set(keys.map(\.image))
        groundTextures.removeAll { !images.contains($0.key.image) }
        let existing = Set(groundTextures.map(\.key)).intersection(keys)
        let label = RegionalAPI.slotLabel(slot)
        var seen = existing
        let pending = assets.filter { seen.insert($0.key).inserted }
        var loaded = existing.count
        groundStatus = "地面テクスチャ \(label)・\(loaded)/\(keys.count)タイル"
        return try await withThrowingTaskGroup(of: Result<RegionalGroundTexture, Error>.self) { group in
            for asset in pending {
                group.addTask {
                    do {
                        let texture = try await RegionalGroundTexture.load(asset, revision: request.revision)
                        return .success(texture)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var firstError: Error?
            while let result = try await group.next() {
                try Task.checkCancellation()
                switch result {
                case .success(let texture):
                    groundTextures.removeAll { $0.key.image == texture.key.image }
                    groundTextures.append(texture)
                    loaded += 1
                    groundStatus = "地面テクスチャ \(label)・\(loaded)/\(keys.count)タイル"
                case .failure(let error):
                    if revalidate, (error as? RegionalAPI.Failure)?.code == "lighting_texture_revision_not_found" {
                        group.cancelAll()
                        return true
                    }
                    if firstError == nil { firstError = error }
                }
            }
            if let firstError {
                groundStatus = "地面テクスチャ \(loaded)/\(keys.count)タイル・\(RegionalAPI.message(for: firstError))"
            }
            return false
        }
    }

    private func loadRoute() async {
        guard mode == .pair else {
            routeLoading = false
            return
        }
        comparison = nil
        routeError = nil
        routeLoading = false
        guard let destination else { return }
        guard let origin else {
            routeError = "出発地を選んでください"
            return
        }
        guard let slot else { return }
        routeLoading = true
        defer { if !Task.isCancelled { routeLoading = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let route = try await RouteCompare.compare(from: origin, to: destination.coordinate, slot: slot)
            try Task.checkCancellation()
            comparison = route
        } catch {
            if !Task.isCancelled { routeError = RegionalAPI.message(for: error) }
        }
    }

    private func clearExplore() {
        exploreTask?.cancel()
        exploreTask = nil
        exploreJobStatus = nil
        exploreLoading = false
        exploreError = nil
        course = nil
        selectedSpot = 0
        showingSpot = false
    }

    private func requestExplore() {
        clearExplore()
        guard let origin else {
            exploreError = "出発地を選んでください"
            return
        }
        let distance = Int(exploreDistance)
        let mode = exploreMode
        exploreLoading = true
        exploreTask = Task {
            defer {
                if !Task.isCancelled {
                    exploreTask = nil
                    exploreLoading = false
                    exploreJobStatus = nil
                }
            }
            do {
                let route = try await RegionalAPI.explore(from: origin, distanceM: distance, mode: mode) { status in
                    if !Task.isCancelled { exploreJobStatus = status }
                }
                try Task.checkCancellation()
                course = try Course(route: route, mode: mode)
            } catch {
                if !Task.isCancelled {
                    if mode == .loop, (error as? RegionalAPI.Failure)?.code == "route_search_limit" {
                        exploreError = "この条件では周回探索の上限に達しました。距離や出発地を調整してください。"
                    } else {
                        exploreError = RegionalAPI.message(for: error)
                    }
                }
            }
        }
    }
}
