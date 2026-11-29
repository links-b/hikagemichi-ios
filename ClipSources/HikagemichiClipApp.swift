import SwiftUI

/// App Clip の入口。
///
/// 親アプリの `HikagemichiApp.swift` は**触らない**（触ると親が壊れる）。
/// UI は `ContentView` 1つの Scene に閉じてあるので、そのまま出すだけで同じ画面が動く。
///
/// Clip には `Resources/buildings.json` を入れていない（15MB の上限と、
/// 「配ってすぐ1本出す」以上のことをさせないため）。
/// `CourseRepository` は buildings が無ければ空配列で続くので、
/// 手元の影の描画だけが出ず、コースと API 由来の日陰率はそのまま動く。
@main
struct HikagemichiClipApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.light)
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    // App Clip Experience の URL（例: https://hikagemichi.example/walk?spot=azabudai）。
                    // 実機に配信しないと試せないので、ここでは受け取って記録するだけ。
                    if let url = activity.webpageURL {
                        print("[Clip] invocation URL: \(url.absoluteString)")
                    }
                }
        }
    }
}
