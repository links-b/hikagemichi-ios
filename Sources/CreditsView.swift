import SwiftUI

struct CreditsView: View {
    static let mapAttribution = "© OpenStreetMap contributors（ODbL）／PLATEAU 2022 東京23区（加工済み）／LINKS:POWER of DATA x DATA 2026ハッカソンイベント"

    @Environment(\.dismiss) private var dismiss
    /// チームAPI が返した帰属表示。**サーバの文字列をそのまま出す**（自分で書き換えない）
    @State private var serverAttribution: [String] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Group {
                        Text("ヒカゲミチ").font(.title2.bold())
                        Text("現在地から、日陰をつないだ散歩コースを出します。建物の影は太陽の位置と建物の高さから計算しています。")
                            .font(.body)
                    }
                    Divider()
                    section("イベント", ["LINKS:POWER of DATA x DATA 2026ハッカソンイベント",
                                     "国土交通省 Project LINKS"])
                    section("データの出典", dataSources)
                    if !serverAttribution.isEmpty {
                        section("チームAPI が返した帰属表示", serverAttribution)
                    }
                    section("チーム", ["ヒカゲミチ"])
                    photoCreditsSection
                    Text("本アプリは上記データを加工して作成したものであり、各提供者が内容を保証するものではありません。")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.surface)
            .navigationTitle("出典・クレジット")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task { await loadServerAttribution() }
        }
    }

    private var repo: CourseRepository { .shared }

    /// 証明書が入っている時だけ、チームAPI の帰属表示を取って**そのまま**並べる。
    /// 取れなければ何も足さない（同梱の1行だけで成り立つようにしてある）。
    private func loadServerAttribution() async {
        guard RegionalAPI.isEnrolled, serverAttribution.isEmpty else { return }
        guard let c = try? await RegionalAPI.plateauTiles() else { return }
        var lines: [String] = []
        if let a = c.attribution { lines.append(a) }
        if let l = c.street_object_layer {
            if let a = l.attribution { lines.append(a) }
            if let lic = l.openstreetmap_license { lines.append(lic) }
        }
        serverAttribution = lines
    }

    private var dataSources: [String] {
        var lines = [
            "建物の形と高さ: 国土交通省 PLATEAU 3D都市モデル（LOD2 実測高さ）",
            "道路・歩道・経路: © OpenStreetMap contributors（ODbL 1.0）／経路探索 Valhalla",
            "地図の表示: Apple マップ（MapKit）",
            "太陽位置の計算: NOAA Solar Calculator の式",
        ]
        if let n = repo.buildingsCount {
            lines.insert("影の計算に使った建物: \(n.formatted())棟"
                + (repo.buildingsSource.map { "（\($0)）" } ?? ""), at: 1)
        }
        // トップレベルの attribution は上のイベント欄と重なるので、重複する部分は足さない
        if let a = repo.attribution, !a.isEmpty, !a.contains("LINKS:POWER") { lines.append(a) }
        return lines
    }

    @ViewBuilder
    private var photoCreditsSection: some View {
        let credits = repo.photoCredits.sorted { $0.key < $1.key }
        if !credits.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("写真").font(.headline).foregroundStyle(Theme.ink)
                Text("いずれも Wikimedia Commons より。")
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                ForEach(credits, id: \.key) { key, c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.commons_file ?? key)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                        Text("\(c.author ?? "作者不明") / \(c.license ?? "ライセンス不明")")
                            .font(.footnote).foregroundStyle(Theme.inkSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(c.commons_file ?? key)。撮影 \(c.author ?? "作者不明")。ライセンス \(c.license ?? "不明")")
                }
            }
        }
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).foregroundStyle(Theme.ink)
            ForEach(lines, id: \.self) { line in
                Text("・" + line).font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
