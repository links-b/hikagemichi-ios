import XCTest

/// 実機さながらに画面を触って、各状態のスクリーンショットを残す。
/// 画像はシミュレータの /tmp に書くので、ホストからは
/// ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/tmp/ で拾える。
final class DemoFlowUITests: XCTestCase {

    private func shoot(_ app: XCUIApplication, _ name: String) {
        let img = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: "/tmp/hkg-\(name).png")
        try? img.write(to: url)
        let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    func testWalkThroughTheWholeScreen() throws {
        let app = XCUIApplication()
        app.launch()

        // 1. 起動直後＝2点間（最短 vs 日陰）。これが主役の画面
        sleep(10)
        shoot(app, "01-launch")

        // 2. 「散歩コース」へ切り替える（起動時は 2点間 が開いている）
        let courseTab = app.buttons["散歩コース"]
        XCTAssertTrue(courseTab.waitForExistence(timeout: 10), "散歩コースのタブが見つからない")
        courseTab.tap()
        sleep(2)

        // 3. 「散歩コースを提案」を押す
        let propose = app.buttons["散歩コースを提案する"]
        XCTAssertTrue(propose.waitForExistence(timeout: 10), "提案ボタンが見つからない")
        propose.tap()
        sleep(5)
        shoot(app, "02-course")

        // 3. カードを横に送る
        let firstCard = app.scrollViews.firstMatch
        if firstCard.exists {
            firstCard.swipeLeft()
            sleep(2)
            firstCard.swipeLeft()
            sleep(3)
            shoot(app, "03-card-swiped")
        }

        // 4. 時刻スライダーを夕方へ（影が伸びる）
        let slider = app.sliders["時刻"]
        XCTAssertTrue(slider.exists, "時刻スライダーが見つからない")
        slider.adjust(toNormalizedSliderPosition: 0.80)   // 16:12 あたり
        sleep(6)
        shoot(app, "04-evening")

        // 5. 朝へ
        slider.adjust(toNormalizedSliderPosition: 0.15)   // 7:06 あたり
        sleep(6)
        shoot(app, "05-morning")

        // 6. 別のコース
        let another = app.buttons["別の散歩コースを提案する"]
        if another.exists {
            another.tap()
            sleep(5)
            shoot(app, "06-another-course")
        }

        // 7. 出典
        app.buttons["出典とクレジット"].tap()
        sleep(2)
        shoot(app, "07-credits")
        app.buttons["閉じる"].tap()
        sleep(1)
    }
}
