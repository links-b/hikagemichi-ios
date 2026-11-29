import SwiftUI

/// 白ベースの無彩色。彩度のある色は「ルート」「現在地」「選択中のスポット」の3つだけ。
enum Theme {
    /// 以前の #1A56FF は彩度が高すぎて画面を支配していたので、落ち着いたインディゴ寄りに
    /// 下げた（#3E63DD・白地とのコントラスト比 5.2:1 で、太字なら十分読める）。
    static let routeBlue = Color(red: 0x3e / 255, green: 0x63 / 255, blue: 0xdd / 255)
    static let routeBlueUI = UIColor(red: 0x3e / 255, green: 0x63 / 255, blue: 0xdd / 255, alpha: 1)
    static let courseRouteUI = UIColor(red: 0x0e / 255, green: 0x73 / 255, blue: 0x63 / 255, alpha: 1)
    static let courseRoute = Color(uiColor: courseRouteUI)
    /// 日陰の区間＝濃い青、日向の区間＝薄い青（同じ色相のまま明度だけ変える）
    static let routeShadeUI = UIColor(red: 0x2a / 255, green: 0x44 / 255, blue: 0xa8 / 255, alpha: 1)
    static let routeSunUI = UIColor(red: 0xa8 / 255, green: 0xbd / 255, blue: 0xf2 / 255, alpha: 1)

    static let ink = Color.black
    static let inkSecondary = Color(white: 0.28)
    static let hairline = Color(white: 0.86)
    static let surface = Color.white
    static let surfaceMuted = Color(white: 0.96)
    static let placeholder = Color(white: 0.90)

    /// 建物の影（グレーの濃淡のみ）
    static let shadowFillUI = UIColor(white: 0.22, alpha: 0.26)
}

// MARK: - 地図の上に浮く物の、ただ1つの作法

/// 浮いている物（検索カード・右上の設定／出典・右下のモード切替）は、
/// **角の丸み・ふち・影・素材を1か所で決める**。
/// 以前は丸い箱と角丸の板が混ざり、半径も 12/13/16/18、影も 10/12 とばらついていて
/// 「寄せ集め」に見えていた。足す時もここを通す。
extension Theme {
    /// 浮いている板の角の丸み。中に入る選択中の塗りは `floatRadius - 5`。
    static let floatRadius: CGFloat = 16
    /// 仕切り線とふちの濃さ（同じ値を使う）
    static let floatEdge = Color.primary.opacity(0.08)
    /// 指で押す所の最小の高さ。行も丸いボタンもこの寸法に揃える。
    static let tapSide: CGFloat = 52
}

/// 浮いている板。素材・ふち・影をこれ1つに集約する。
struct FloatingPanel: ViewModifier {
    var radius: CGFloat = Theme.floatRadius
    func body(content: Content) -> some View {
        content
            .background(.regularMaterial,
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.floatEdge, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
    }
}

/// 板の中の仕切り線。左の余白だけ呼び出し側で決める。
struct PanelDivider: View {
    var inset: CGFloat = 0
    var body: some View {
        Rectangle()
            .fill(Theme.floatEdge)
            .frame(height: 0.5)
            .padding(.leading, inset)
    }
}

extension View {
    func floatingPanel(radius: CGFloat = Theme.floatRadius) -> some View {
        modifier(FloatingPanel(radius: radius))
    }
}
