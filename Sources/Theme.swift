import SwiftUI

/// 白ベースの無彩色。彩度のある色は「ルート」「現在地」「選択中のスポット」の3つだけ。
enum Theme {
    static let routeBlue = Color(red: 0x1a / 255, green: 0x56 / 255, blue: 0xff / 255)
    static let routeBlueUI = UIColor(red: 0x1a / 255, green: 0x56 / 255, blue: 0xff / 255, alpha: 1)

    static let ink = Color.black
    static let inkSecondary = Color(white: 0.28)
    static let hairline = Color(white: 0.86)
    static let surface = Color.white
    static let surfaceMuted = Color(white: 0.96)
    static let placeholder = Color(white: 0.90)

    /// 建物の影（グレーの濃淡のみ）
    static let shadowFillUI = UIColor(white: 0.22, alpha: 0.26)
}
