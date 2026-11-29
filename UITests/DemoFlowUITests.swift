import XCTest

final class DemoFlowUITests: XCTestCase {
    func testModeRailKeepsNavigationAvailableIn3D() {
        let app = XCUIApplication()
        app.launch()
        let destination = app.buttons["行き先を検索"]
        XCTAssertTrue(destination.waitForExistence(timeout: 10))

        app.buttons["3D表示"].tap()
        XCTAssertTrue(app.buttons["PLATEAU"].waitForExistence(timeout: 10))
        XCTAssertFalse(destination.exists)

        app.buttons["散歩コース"].tap()
        XCTAssertTrue(app.buttons["この距離で散歩を作る"].waitForExistence(timeout: 10))

        app.buttons["2点間のルート"].tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
    }

    func testSearchThenCompareRoutes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("-diag")
        app.launch()
        let destination = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "行き先を検索")).firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 15))
        XCTAssertFalse(text(in: app, startingWith: "最短ルートは").exists)

        try selectPlace("麻布台ヒルズ", using: app.buttons["出発地を選ぶ"], in: app)
        try selectPlace("六本木ヒルズ", using: destination, in: app)
        XCTAssertTrue(text(in: app, startingWith: "最短ルートは").waitForExistence(timeout: 70), app.debugDescription)
        XCTAssertTrue(text(in: app, startingWith: "日陰ルートは").exists)
        XCTAssertTrue(text(in: app, startingWith: "この経路の出どころはチームAPI").exists)
        shoot("regional-route")
    }

    func testCoursesAndExplore() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let courseTab = app.buttons["散歩コース"]
        XCTAssertTrue(courseTab.waitForExistence(timeout: 15))
        courseTab.tap()
        let make = app.buttons["この距離で散歩を作る"]
        XCTAssertTrue(make.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["ぐるっと一周の散歩"].exists)
        XCTAssertFalse(app.staticTexts["片道の散歩"].exists)

        try selectPlace("麻布台ヒルズ", using: app.buttons["出発地を選ぶ"], in: app)
        app.buttons["片道"].tap()
        make.tap()
        XCTAssertTrue(app.staticTexts["片道の散歩"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.staticTexts["ぐるっと一周の散歩"].exists)
        shoot("regional-explore")
    }

    func testSettingsShowsHostAndEnrollment() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.buttons["クライアント証明書のファイルを選ぶ"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "elb.amazonaws.com")).firstMatch.exists)
        app.buttons["閉じる"].tap()
    }

    func testLoadsTheVisibleGroundTextureTiles() throws {
        let app = XCUIApplication()
        app.launch()
        let status = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "地面テクスチャ ", "タイル")).firstMatch
        if !status.waitForExistence(timeout: 18) {
            let missingIdentity = app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS %@", "クライアント証明書が端末に入っていません")).firstMatch
            if missingIdentity.exists { throw XCTSkip("実通信の検証にはクライアント証明書が必要です") }
            XCTFail("地面テクスチャの取得が始まりませんでした")
            return
        }
        let allVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard status.exists else { return false }
            let quantities = status.label.split { !$0.isNumber }.suffix(2).compactMap { Int($0) }
            return quantities.count == 2 && quantities[0] == quantities[1] && quantities[0] > 1
        }, object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [allVisible], timeout: 75), .completed, status.label)
        shoot("visible-ground-textures")
    }

    func testCredits() {
        let app = XCUIApplication()
        app.launch()
        let credits = app.buttons["出典とクレジット"]
        XCTAssertTrue(credits.waitForExistence(timeout: 15))
        credits.tap()
        XCTAssertTrue(app.navigationBars["出典・クレジット"].waitForExistence(timeout: 10))
        app.buttons["閉じる"].tap()
    }

    private func selectPlace(_ name: String, using button: XCUIElement, in app: XCUIApplication) throws {
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let field = app.textFields["place-search-query"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let missingIdentity = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "クライアント証明書が入っていない")).firstMatch
        if missingIdentity.exists {
            throw XCTSkip("実通信の検証には Regional API のクライアント証明書が必要です")
        }
        field.tap()
        field.typeText(name)
        let result = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + "。")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), app.debugDescription)
        result.tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
    }

    private func text(in app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
