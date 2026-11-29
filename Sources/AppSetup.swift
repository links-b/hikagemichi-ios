import Foundation

/// 起動時に 1 回だけやること。重い処理はここに置かない（起動が遅れる）。
enum AppSetup {
    static func run() {
        _ = Launch.start          // プロセス開始時刻を先に拾っておく
        configureImageCache()
        // `-p12 <パス> -p12pass <…>` が付いている時だけ（シミュレータでの確認用）
        RegionalEnrollment.importFromLaunchArgumentsIfNeeded()
        // 端末ごとの手作業（CAの信頼設定・.p12 の取り込み）をやめ、同梱の物で自動的に繋ぐ
        RegionalBundledCredentials.enrollIfNeeded()
    }

    /// スポットの写真は S3 の固定 URL。既定の `URLCache` は小さく、
    /// カードを送って戻るたびに取りに行ってプレースホルダが一瞬見えていた。
    /// メモリ 32MB / ディスク 256MB にしておけば 2 回目以降は即出る。
    private static func configureImageCache() {
        let cache = URLCache(memoryCapacity: 32 * 1024 * 1024,
                             diskCapacity: 256 * 1024 * 1024,
                             directory: nil)
        URLCache.shared = cache
        // `URLSession.shared.configuration` は読み取り専用の複製なので、
        // そこに差すことはできない。実際に写真を取るのは `ImageLoader` 側の
        // 自前セッション（同じ URLCache ＋ returnCacheDataElseLoad）。
        ImageLoader.shared.prepare(cache: cache)
    }
}
