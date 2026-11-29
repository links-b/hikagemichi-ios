import SwiftUI
import CoreLocation

/// 目的地を名前で探す画面。入力 → 候補一覧 → 選ぶと経路。
///
/// 第一候補は本番 API の `/v1/places/search`、**証明書が無い今の既定は同梱データ**
/// （6,263 件・完全オフライン）。どちらで引いたかは一覧の上に小さく出す。
struct DestinationSearchView: View {
    /// 近い順の基準（現在地）
    let near: CLLocationCoordinate2D
    var onPick: (PlaceHit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [PlaceHit] = []
    @State private var searching = false
    @State private var sourceLabel = ""
    @State private var elapsedMs: Double? = nil
    @State private var task: Task<Void, Never>? = nil
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                statusLine
                List {
                    ForEach(hits) { hit in
                        Button { onPick(hit); dismiss() } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(hit.name)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Theme.ink)
                                Text(hit.detailLine)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("\(hit.name)。\(hit.detailLine)")
                        .accessibilityHint("ここまでの最短ルートと日陰ルートを比べます")
                    }
                    if hits.isEmpty && !query.isEmpty && !searching {
                        Text("見つかりませんでした")
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("行き先を探す")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task {
                focused = true
                // 索引は main の外で作る（読み込み＋2-gram 索引の実測は README）
                Task.detached(priority: .userInitiated) { PlaceIndex.shared.loadIfNeeded() }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSecondary)
            TextField("施設・店・駅の名前", text: $query)
                .focused($focused)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel("行き先の名前")
                .onChange(of: query) { _, _ in schedule() }
            if !query.isEmpty {
                Button { query = ""; hits = [] } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkSecondary)
                }
                .accessibilityLabel("入力を消す")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Theme.surfaceMuted)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            if searching { ProgressView().controlSize(.mini) }
            Text(statusText)
                .font(.caption)
                .foregroundStyle(Color(white: 0.45))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .accessibilityLabel(statusText)
    }

    private var statusText: String {
        if query.isEmpty {
            return "端末に \(PlaceIndex.shared.count) 件（麻布台の台帳・館内の店・OSM の目印）"
        }
        if searching { return "さがしています…" }
        var t = "\(hits.count)件"
        if !sourceLabel.isEmpty { t += "・" + sourceLabel }
        if let ms = elapsedMs { t += String(format: "・%.1fms", ms) }
        return t
    }

    /// 1文字ごとに叩かない（本番 API 側は WAF が 60秒・同一IPで約100）。
    private func schedule() {
        task?.cancel()
        let q = query
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            hits = []; sourceLabel = ""; elapsedMs = nil; return
        }
        task = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            searching = true
            defer { searching = false }
            let t0 = CFAbsoluteTimeGetCurrent()

            // 1段目: 本番 API（証明書がある時だけ・2文字以上）
            if RegionalAPI.isEnrolled, q.trimmingCharacters(in: .whitespaces).count >= 2 {
                if let found = try? await RegionalAPI.searchPlaces(q, limit: 20, near: near), !found.isEmpty {
                    if Task.isCancelled { return }
                    hits = found
                    sourceLabel = PlaceHit.Origin.regional.label
                    elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    Perf.log(String(format: "地点検索（チームAPI）%.0fms %d件", elapsedMs ?? 0, found.count))
                    return
                }
            }
            // 2段目: 同梱データ（オフライン）
            let found = await Task.detached(priority: .userInitiated) {
                PlaceIndex.shared.search(q, near: near, limit: 30)
            }.value
            if Task.isCancelled { return }
            hits = found
            sourceLabel = PlaceHit.Origin.bundled.label
            elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            Perf.log(String(format: "地点検索（同梱）%.1fms %d件 「%@」", elapsedMs ?? 0, found.count, q))
        }
    }
}
