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
        print("[perf] \(message)")
        #endif
    }
}
