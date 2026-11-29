import SwiftUI

/// 画面の**右下**に縦に並ぶ3つの切り替え。親指の届く所に置き、地図を隠さない。
///
/// アイコンは SF Symbols の寄せ集めだと線の太さと余白がばらつくので、
/// **3つとも同じ 24pt の枠・同じ 2pt の線・同じ丸い端**で自分で描いている。
/// - 2点間：出発の丸 → 行き先の丸を結ぶ曲線
/// - 散歩：出発点から出て戻ってくる輪（巡回）
/// - 3D：記号にすると他の2つと意味の層が揃わないので**文字のまま**
struct ModeRail: View {
    @Binding var mode: ContentView.Mode

    var body: some View {
        // Apple のマップの操作群と同じで、**3つを1枚の板にまとめる**。
        // 丸い箱を3つ浮かせると、同じ系統の操作に見えず安っぽくなる。
        VStack(spacing: 0) {
            ForEach(Array(ContentView.Mode.allCases.enumerated()), id: \.element.id) { i, m in
                if i > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)
                }
                Button { mode = m } label: { item(m, on: m == mode) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.a11yLabel)
                    .accessibilityAddTraits(m == mode ? [.isButton, .isSelected] : [.isButton])
            }
        }
        .frame(width: 58)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private func item(_ m: ContentView.Mode, on: Bool) -> some View {
        VStack(spacing: 2) {
            // 3D は字そのものがアイコンなので、22pt の枠に押し込めると「…」になる
            glyph(m, on: on).frame(width: m == .view3d ? 44 : 22, height: 22)
            if m != .view3d {
                Text(m.label)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .foregroundStyle(on ? Color.white : Theme.ink)
        .frame(width: 58, height: 54)
        .background {
            if on {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Theme.routeBlue)
                    .padding(4)
            }
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.16), value: on)
    }

    @ViewBuilder
    private func glyph(_ m: ContentView.Mode, on: Bool) -> some View {
        switch m {
        case .pair:   PairGlyph()
        case .course: LoopGlyph()
        case .view3d:
            Text("3D")
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .fixedSize()
        }
    }
}

/// 出発の丸から行き先の丸へ、ひと曲がりして伸びる線。
private struct PairGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let a = CGPoint(x: w * 0.22, y: h * 0.78)      // 出発
            let b = CGPoint(x: w * 0.78, y: h * 0.22)      // 行き先
            var line = Path()
            line.move(to: a)
            line.addCurve(to: b,
                          control1: CGPoint(x: w * 0.22, y: h * 0.30),
                          control2: CGPoint(x: w * 0.78, y: h * 0.70))
            ctx.stroke(line, with: .color(.primary),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
            // 出発は輪、行き先は塗りつぶし（どちらが「いま居る所」か分かるように）
            let r: CGFloat = 3.6
            ctx.stroke(Path(ellipseIn: CGRect(x: a.x - r, y: a.y - r, width: r * 2, height: r * 2)),
                       with: .color(.primary), lineWidth: 2)
            ctx.fill(Path(ellipseIn: CGRect(x: b.x - r, y: b.y - r, width: r * 2, height: r * 2)),
                     with: .color(.primary))
        }
        .foregroundStyle(.primary)
    }
}

/// 出発点から出て、ぐるっと回って同じ所に戻る輪。
private struct LoopGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let rect = CGRect(x: w * 0.16, y: h * 0.16, width: w * 0.68, height: h * 0.68)
            var loop = Path()
            loop.addArc(center: CGPoint(x: rect.midX, y: rect.midY),
                        radius: rect.width / 2,
                        startAngle: .degrees(70), endAngle: .degrees(390),
                        clockwise: false)
            ctx.stroke(loop, with: .color(.primary),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
            // 輪の切れ目に矢じり（進む向き）
            var head = Path()
            let tip = CGPoint(x: rect.midX + rect.width / 2 * cos(.pi / 180 * 70),
                              y: rect.midY + rect.width / 2 * sin(.pi / 180 * 70))
            head.move(to: CGPoint(x: tip.x - 4.2, y: tip.y - 1.2))
            head.addLine(to: tip)
            head.addLine(to: CGPoint(x: tip.x - 0.6, y: tip.y - 4.6))
            ctx.stroke(head, with: .color(.primary),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // 発着点
            ctx.fill(Path(ellipseIn: CGRect(x: rect.midX - 2.6, y: rect.maxY - 2.6,
                                            width: 5.2, height: 5.2)),
                     with: .color(.primary))
        }
        .foregroundStyle(.primary)
    }
}
