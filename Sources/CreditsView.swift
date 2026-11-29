import SwiftUI

struct CreditsView: View {
    @Environment(\.dismiss) private var dismiss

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
                    section("データの出典", [
                        "建物の形と高さ: 国土交通省 PLATEAU（3D都市モデル）",
                        "道路・歩道・地物: © OpenStreetMap contributors（ODbL 1.0）",
                        "地図の表示: Apple マップ（MapKit）",
                        "太陽位置の計算: NOAA Solar Calculator の式",
                    ])
                    section("チーム", ["ヒカゲミチ"])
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
