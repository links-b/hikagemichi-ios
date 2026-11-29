import Foundation

/// 外に出る先は**チームの本番 API 1本だけ**（`RegionalAPI`）。
///
/// 2026-11-29 に自前の AWS（Lambda Function URL の `/v1/courses`・`/v1/route` と、
/// 写真の S3）を全部閉じた。バックエンドが二重になるのを避けるため。
/// いまの二段構えは:
///
/// 経路も地点検索もチームの API だけで出す（2026-11-29 13:19 に端末内の計算を全部やめた）。
/// 端末に残っているのは**データだけ**（散歩コース4本・写真11枚・PLATEAU の建物）で、
/// 計算の代わりはしない。取れない時は理由を出す。
///
/// なので「自前サーバのベース URL」も「写真の S3」もここには無い。
/// 写真は `Resources/photos/` に同梱した11枚を `BundledPhoto` から引く。
enum API {
    static let jst: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

/// 太陽の位置（画面に出す用）。もとは `/v1/courses` の応答に入っていた物。
struct SunInfo {
    let elevation_deg: Double
    let azimuth_deg: Double
    let daylight: Bool
}

/// スポットの写真。**ネットを使わない**（`Resources/photos/` の11枚）。
enum BundledPhoto {
    /// `courses.json` の `spots[].photo`（例 `tokyo-tower.jpg`）から同梱ファイルを引く。
    /// 無い物は nil（0 や空の画像で埋めない＝プレースホルダはカード側の仕事）。
    static func url(_ name: String?) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return Bundle.main.url(forResource: stem, withExtension: ext.isEmpty ? "jpg" : ext)
    }

    /// 11枚そろっているか（起動時に数えて記録する。欠けたまま進めないため）
    static func audit(expected: [String]) -> (found: Int, missing: [String]) {
        var missing: [String] = []
        for n in expected where url(n) == nil { missing.append(n) }
        return (expected.count - missing.count, missing)
    }
}
