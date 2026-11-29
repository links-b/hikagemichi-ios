import SwiftUI

/// 画面の**右下**に縦に並ぶ3つの切り替え。親指の届く所に置き、地図を隠さない。
///
/// - 2点間：出発と行き先の2点を結ぶ経路（`point.topleft.down.to.point.bottomright.curvepath`）
/// - 散歩：現在地から出て巡って帰る輪（`arrow.triangle.capsulepath`）
/// - 3D：記号で表しにくいので**文字で「3D」**
struct ModeRail: View {
    @Binding var mode: ContentView.Mode

    var body: some View {
        VStack(spacing: 10) {
            ForEach(ContentView.Mode.allCases) { m in
                Button {
                    mode = m
                } label: {
                    chip(m, on: m == mode)
                }
                .accessibilityLabel(m.a11yLabel)
                .accessibilityAddTraits(m == mode ? [.isButton, .isSelected] : [.isButton])
            }
        }
    }

    @ViewBuilder
    private func chip(_ m: ContentView.Mode, on: Bool) -> some View {
        Group {
            switch m {
            case .pair:
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.system(size: 20, weight: .semibold))
            case .course:
                Image(systemName: "arrow.triangle.capsulepath")
                    .font(.system(size: 20, weight: .semibold))
            case .view3d:
                Text("3D")
                    .font(.system(size: 17, weight: .heavy, design: .rounded))
            }
        }
        .foregroundStyle(on ? Color.white : Theme.ink)
        .frame(width: 52, height: 52)
        .background(on ? Theme.routeBlue : Theme.surface.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(on ? Color.clear : Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
    }
}
