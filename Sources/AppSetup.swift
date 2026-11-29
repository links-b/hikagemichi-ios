import Foundation

enum AppSetup {
    static func run() {
        RegionalEnrollment.importFromLaunchArgumentsIfNeeded()
        // 端末ごとの手作業（CAの信頼設定・.p12 の取り込み）をやめ、同梱の物で自動的に繋ぐ
        RegionalBundledCredentials.enrollIfNeeded()
    }
}

enum Perf {
    static func log(_ message: String) {
        #if DEBUG
        // print だけだと `simctl launch --console` の出力がパイプ越しに
        // ブロックバッファされて1行も見えない（2026-11-29 に30分溶かした）。
        // NSLog は unified log に出るので `simctl spawn … log show` で必ず拾える。
        print("[perf] \(message)")
        NSLog("[perf] %@", message)
        #endif
    }
}
