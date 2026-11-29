import Foundation

enum AppSetup {
    static func run() {
        RegionalEnrollment.importFromLaunchArgumentsIfNeeded()
    }
}

enum Perf {
    static func log(_ message: String) {
        #if DEBUG
        print("[perf] \(message)")
        #endif
    }
}
