import SwiftUI

/// 白ベースの無彩色。彩度のある色は「ルート」「現在地」「選択中のスポット」の3つだけ。
enum Theme {
    static let routeBlue = Color(red: 0x1a / 255, green: 0x56 / 255, blue: 0xff / 255)
    static let routeBlueUI = UIColor(red: 0x1a / 255, green: 0x56 / 255, blue: 0xff / 255, alpha: 1)
    /// 日陰の区間＝濃い青、日向の区間＝薄い青（同じ色相のまま明度だけ変える）
    static let routeShadeUI = UIColor(red: 0x10 / 255, green: 0x33 / 255, blue: 0xa8 / 255, alpha: 1)
    static let routeSunUI = UIColor(red: 0x7c / 255, green: 0xa2 / 255, blue: 0xff / 255, alpha: 1)

    static let ink = Color.black
    static let inkSecondary = Color(white: 0.28)
    static let hairline = Color(white: 0.86)
    static let surface = Color.white
    static let surfaceMuted = Color(white: 0.96)
    static let placeholder = Color(white: 0.90)

    /// 建物の影（グレーの濃淡のみ）
    static let shadowFillUI = UIColor(white: 0.22, alpha: 0.26)
}
