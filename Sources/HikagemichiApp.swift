import SwiftUI

@main
struct HikagemichiApp: App {
    var body: some Scene {
        // App Clip を後から足せるよう、UI はこの1つの Scene に閉じている。
        WindowGroup {
            ContentView()
                .preferredColorScheme(.light)
        }
    }
}
