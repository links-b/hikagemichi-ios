import SwiftUI

/// 2026-11-29 に中身を畳んだ。
/// 地図上の「写真の丸」＋押した時に広がる詳細（`SpotDetailView`）に役割を寄せたので、
/// 下の横スワイプのカードは出さない。ContentView 側の呼び出しはそのまま残してある
/// （呼び出し行の削除は本人の担当）。
struct SpotCardsView: View {
    let course: Course
    @Binding var selectedIndex: Int

    var body: some View { EmptyView() }
}
