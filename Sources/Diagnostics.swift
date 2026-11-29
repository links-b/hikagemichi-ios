import Foundation

/// 開発側だけが見たい数字（slot・判定の内部名・ミリ秒・件数・棟数・fps）の出し分け。
///
/// 日射や日陰は**30分ごとの計算結果**を使っているが、それは中の都合であって
/// 使う人には関係がない。既定では画面に出さず、`-diag` を付けて起動した時だけ出す。
enum Diagnostics {
    static let on: Bool = ProcessInfo.processInfo.arguments.contains("-diag")
}
