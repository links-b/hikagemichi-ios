import Foundation

/// 静的な写真の配信元。経路・観測データは RegionalAPI が扱う。
enum API {
    /// スポットの写真（1024px）。`photo` はファイル名だけなのでここに繋ぐ。
    static let photoBase = URL(string: "https://hikagemichi-assets-477797644669.s3.ap-northeast-1.amazonaws.com/photos/")!

    static func photoURL(_ name: String?) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        return photoBase.appendingPathComponent(name)
    }
}
