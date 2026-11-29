import SwiftUI
import CoreLocation

/// 目的地を名前で探す画面。入力 → 候補一覧 → 選ぶと経路。
///
/// 第一候補は本番 API の `/v1/places/search`、**証明書が無い今の既定は同梱データ**
/// （6,263 件・完全オフライン）。どちらで引いたかは一覧の上に小さく出す。
struct DestinationSearchView: View {
    /// 近い順の基準（現在地）
    let near: CLLocationCoordinate2D
    /// 出発地を選ぶために開かれたか（行き先と同じ検索を使い回す）
    var isOrigin: Bool = false
    /// 出発地を現在地に戻す（出発地のときだけ出す）
    var onUseCurrent: (() -> Void)? = nil
    var onPick: (PlaceHit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [PlaceHit] = []
    @State private var searching = false
    @State private var sourceLabel = ""
    @State private var elapsedMs: Double? = nil
    @State private var task: Task<Void, Never>? = nil
    /// 取れなかった理由（端末で代わりに探さない）
    @State private var failure: String? = nil
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                statusLine
                List {
                    if isOrigin {
                        Button {
                            onUseCurrent?()
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "location.fill").foregroundStyle(Theme.routeBlue)
                                Text("現在地にする")
                                    .font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("出発地を現在地にする")
                    }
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
                        .accessibilityHint(isOrigin ? "ここを出発地にします" : "ここまでの最短ルートと日陰ルートを比べます")
                    }
                    if let failure, !searching {
                        Text(failure)
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(failure)
                    } else if hits.isEmpty && !query.isEmpty && !searching {
                        Text("見つかりませんでした")
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle(isOrigin ? "出発地を探す" : "行き先を探す")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task {
                focused = true
                // 索引は main の外で作る（読み込み＋2-gram 索引の実測は README）
                // 端末側の索引は持たない（検索は `/v1/places/search` だけ）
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
                .accessibilityLabel(isOrigin ? "出発地の名前" : "行き先の名前")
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
            if !RegionalAPI.isEnrolled {
                return "クライアント証明書が入っていないので検索できません（設定から取り込めます）"
            }
            return Diagnostics.on ? "チームAPI（/v1/places/search）で探します" : ""
        }
        if searching { return "さがしています…" }
        if let failure { return failure }
        var t = "\(hits.count)件"
        guard Diagnostics.on else { return t }
        if !sourceLabel.isEmpty { t += "・" + sourceLabel }
        if let ms = elapsedMs { t += String(format: "・%.1fms", ms) }
        return t
    }

    /// 1文字ごとに叩かない（WAF が 60秒・同一IPで約100リクエスト）。
    /// **端末側の代わりの検索は持たない**。取れなければ理由を出す。
    private func schedule() {
        task?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { hits = []; sourceLabel = ""; elapsedMs = nil; failure = nil; return }
        task = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            guard q.count >= 2 else {
                hits = []; failure = "2文字以上で探します"; return
            }
            searching = true
            defer { searching = false }
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let found = try await RegionalAPI.searchPlaces(q, limit: 20, near: near)
                if Task.isCancelled { return }
                hits = found
                failure = nil
                sourceLabel = PlaceHit.Origin.regional.label
                elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                Perf.log(String(format: "地点検索（チームAPI）%.0fms %d件 「%@」", elapsedMs ?? 0, found.count, q))
            } catch {
                if Task.isCancelled { return }
                let f = (error as? RegionalAPI.Failure) ?? RegionalAPI.classify(error)
                hits = []
                failure = f.description
                elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                Perf.log("地点検索 失敗: " + f.description)
            }
        }
    }
}
