import SwiftUI

struct CreditsView: View {
    static let mapAttribution = "© OpenStreetMap contributors（ODbL）／PLATEAU 2022 東京23区（加工済み）／LINKS:POWER of DATA x DATA 2026ハッカソンイベント"

    @Environment(\.dismiss) private var dismiss
    @State private var serverAttribution: [String] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("ヒカゲミチ").font(.title2.bold())
                    Text("AWS の経路・日射・建物データを表示する散歩アプリです。")
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("データの出典").font(.headline)
                        Link("© OpenStreetMap contributors（ODbL 1.0）",
                             destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                        Link("PLATEAU 2022 東京23区（加工済み）",
                             destination: URL(string: "https://www.geospatial.jp/ckan/dataset/plateau-tokyo23ku-2022")!)
                        Text("地点検索は Amazon Location Service Places を利用しています。")
                    }
                    if !serverAttribution.isEmpty {
                        section("AWS API の帰属表示", serverAttribution)
                    }
                    section("イベント", ["LINKS:POWER of DATA x DATA 2026ハッカソンイベント",
                                     "国土交通省 Project LINKS"])
                    Text("各データの提供者がアプリの内容を保証するものではありません。")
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

    private func loadServerAttribution() async {
        guard RegionalAPI.isEnrolled else { return }

        async let osm = try? RegionalAPI.osmTiles()
        async let plateau = try? RegionalAPI.plateauTiles()
        let (map, buildings) = await (osm, plateau)
        let streetObjects = buildings?.street_object_layer
        let entries = [map?.attribution?.text, buildings?.attribution,
                       streetObjects?.attribution, streetObjects?.openstreetmap_license]
        var seen = Set<String>()
        serverAttribution = entries.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).foregroundStyle(Theme.ink)
            ForEach(lines, id: \.self) { line in
                Text(line).font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
