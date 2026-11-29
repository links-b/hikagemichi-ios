import UIKit

/// スポット写真の読み込み。
///
/// `AsyncImage` をそのまま使っていたので、カードを送って戻るたびに S3 へ取りに行き、
/// 戻った一瞬だけグレーのプレースホルダが見えていた（S3 が Cache-Control を付けてこないので
/// 既定の `useProtocolCachePolicy` では貯まらない）。
/// ここでは
///  - デコード済みの `UIImage` をメモリに持つ（2 回目は同じフレームで出る）
///  - 自前セッションに `URLCache`（メモリ 32MB / ディスク 256MB）＋ `returnCacheDataElseLoad`
/// の二段にしてある。
final class ImageLoader {
    static let shared = ImageLoader()

    private let memory: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()
    private var session: URLSession = .shared

    func prepare(cache: URLCache) {
        let config = URLSessionConfiguration.default
        config.urlCache = cache
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
    }

    /// すぐ出せるならその場で返す（画面を描くスレッドから呼ぶ）
    func cached(_ url: URL) -> UIImage? { memory.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        do {
            let (data, _) = try await session.data(from: url)
            guard let image = UIImage(data: data) else { return nil }
            memory.setObject(image, forKey: url as NSURL,
                             cost: data.count)
            return image
        } catch {
            return nil
        }
    }
}
