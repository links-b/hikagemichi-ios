import XCTest

/// 実機さながらに画面を触って、各状態のスクリーンショットを残す。
/// 画像はシミュレータの /tmp に書くので、ホストからは
/// ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/tmp/ で拾える。
final class DemoFlowUITests: XCTestCase {

    private func shoot(_ name: String) {
        let img = XCUIScreen.main.screenshot().pngRepresentation
        try? img.write(to: URL(fileURLWithPath: "/tmp/hkg-\(name).png"))
        let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    /// 本線: 目的地を検索 → 選ぶ → 最短と日陰が並ぶ
    func testSearchThenCompareRoutes() throws {
        let app = XCUIApplication()
        app.launch()

        // 起動直後は「2点間」。既定の行き先（六本木ヒルズ）で経路が出る
        sleep(10)
        shoot("01-launch")

        // 行き先の検索を開く
        let searchButton = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '行き先を検索'")).firstMatch
        XCTAssertTrue(searchButton.waitForExistence(timeout: 15), "行き先を検索のボタンが無い")
        searchButton.tap()

        let field = app.textFields["行き先の名前"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "検索の入力欄が無い")
        field.tap()
        field.typeText("東京タワー")
        sleep(2)
        shoot("08-search")

        // 検索はチームAPI だけ（端末では探さない）。証明書が無い・届かない時は
        // **候補が出ない代わりに理由が出ている**こと。どちらでも画面は壊れない。
        let cells = app.cells
        if cells.count > 0 {
            cells.element(boundBy: 0).tap()
            sleep(10)
            shoot("09-route")
            // 経路が取れたら最短／日陰の行、取れなければ理由の1行が出る
            let shown = app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS '最短ルートは' OR label CONTAINS '日陰ルートは'"
                     + " OR label CONTAINS '経路を取れませんでした'"
                     + " OR label CONTAINS 'クライアント証明書'")).count
            XCTAssertGreaterThan(shown, 0,
                "経路の結果（最短／日陰）も、取れない理由の1行も出ていない。"
                + "API 一本化後は必ずどちらかが出る（0% や空の経路を作らない）")
        } else {
            let reason = app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS 'クライアント証明書' OR label CONTAINS '接続できません'"
                     + " OR label CONTAINS 'HTTP' OR label CONTAINS '見つかりませんでした'")).count
            shoot("09-route")
            XCTAssertGreaterThan(reason, 0,
                "候補が0件なのに理由も出ていない。検索はチームAPI だけなので、"
                + "繋がらない時は識別情報／信頼／接続のどれで落ちたかを出す")
        }
    }

    /// 散歩コースと時刻スライダー、散歩を作る（explore）
    func testCoursesAndExplore() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(8)

        let courseTab = app.buttons["散歩コース"]
        XCTAssertTrue(courseTab.waitForExistence(timeout: 10), "散歩コースのタブが見つからない")
        courseTab.tap()
        sleep(2)

        let propose = app.buttons["散歩コースを提案する"]
        XCTAssertTrue(propose.waitForExistence(timeout: 10), "提案ボタンが見つからない")
        propose.tap()
        sleep(5)
        shoot("02-course")

        // 時刻スライダーを夕方へ（影が伸びる）
        let slider = app.sliders["時刻"]
        XCTAssertTrue(slider.exists, "時刻スライダーが見つからない")
        slider.adjust(toNormalizedSliderPosition: 0.80)   // 16:12 あたり
        sleep(6)
        shoot("04-evening")

        // 散歩を作る（explore）。証明書が無ければ同梱のコースに落ちるが、画面は必ず出る
        let make = app.buttons["この距離で散歩を作る"]
        XCTAssertTrue(make.waitForExistence(timeout: 10), "散歩を作るボタンが無い")
        make.tap()
        sleep(6)
        shoot("10-explore")
    }

    /// 設定（証明書の取り込みとホスト名）が開いて、既定のホストが出ている
    func testSettingsShowsHostAndEnrollment() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(6)
        app.buttons["設定"].tap()
        sleep(2)
        shoot("11-settings")
        XCTAssertTrue(app.buttons["クライアント証明書のファイルを選ぶ"].waitForExistence(timeout: 10),
                      "証明書の取り込み導線が無い")
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'elb.amazonaws.com'")).count > 0,
                      "既定のホスト名が出ていない")
        app.buttons["閉じる"].tap()
    }

    /// 出典（運営の必須要件）
    func testCredits() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(6)
        app.buttons["出典とクレジット"].tap()
        sleep(2)
        shoot("07-credits")
        app.buttons["閉じる"].tap()
    }
}
