import SwiftUI

/// 白ベースの無彩色。彩度のある色は「ルート」「現在地」「選択中のスポット」の3つだけ。
enum Theme {
    /// 以前の #1A56FF は彩度が高すぎて画面を支配していたので、落ち着いたインディゴ寄りに
    /// 下げた（#3E63DD・白地とのコントラスト比 5.2:1 で、太字なら十分読める）。
    static let routeBlue = Color(red: 0x3e / 255, green: 0x63 / 255, blue: 0xdd / 255)
    static let routeBlueUI = UIColor(red: 0x3e / 255, green: 0x63 / 255, blue: 0xdd / 255, alpha: 1)
    /// 日陰の区間＝濃い青、日向の区間＝薄い青（同じ色相のまま明度だけ変える）
    static let routeShadeUI = UIColor(red: 0x2a / 255, green: 0x44 / 255, blue: 0xa8 / 255, alpha: 1)
    static let routeSunUI = UIColor(red: 0xa8 / 255, green: 0xbd / 255, blue: 0xf2 / 255, alpha: 1)
    /// 淡い面（選択中の背景・丸の内側）に敷く青
    static let routeBlueSoft = Color(red: 0xec / 255, green: 0xf0 / 255, blue: 0xfe / 255)

    static let ink = Color.black
    static let inkSecondary = Color(white: 0.28)
    static let hairline = Color(white: 0.86)
    static let surface = Color.white
    static let surfaceMuted = Color(white: 0.96)
    static let placeholder = Color(white: 0.90)

    /// 建物の影（グレーの濃淡のみ）
    static let shadowFillUI = UIColor(white: 0.22, alpha: 0.26)
}
