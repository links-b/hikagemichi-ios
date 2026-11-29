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
        XCTAssertTrue(app.staticTexts["現在地から"].waitForExistence(timeout: 10))

        app.buttons["2点間のルート"].tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
    }

    func testEnrolled3DTilesSurviveRepeatedModeSwitches() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let pair = app.buttons["2点間のルート"]
        let walk = app.buttons["散歩コース"]
        let scene = app.buttons["3D表示"]
        XCTAssertTrue(scene.waitForExistence(timeout: 15))

        scene.tap()
        let plateau = app.buttons["PLATEAU"]
        XCTAssertTrue(plateau.waitForExistence(timeout: 10))
        let noIdentity = app.staticTexts["クライアント証明書が端末に入っていません"]
        let plateauTiles = sceneProgress(in: app, matching: "チームAPI USDZ・")
        let sceneReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            plateauTiles.exists || noIdentity.exists
        }, object: app)
        if XCTWaiter.wait(for: [sceneReady], timeout: 30) == .completed, noIdentity.exists {
            throw XCTSkip("3Dの実データ検証にはRegional APIのクライアント証明書が必要です")
        }
        XCTAssertTrue(waitForCompleteSceneTiles(plateauTiles, minimum: 3), app.debugDescription)
        shoot("plateau-regional-tiles")

        app.buttons["ベイク済み照明"].tap()
        let bakedTiles = sceneProgress(in: app, matching: "JST・")
        XCTAssertTrue(waitForCompleteSceneTiles(bakedTiles, minimum: 2), app.debugDescription)
        shoot("baked-regional-tiles")

        walk.tap()
        XCTAssertTrue(app.staticTexts["現在地から"].waitForExistence(timeout: 10))
        scene.tap()
        XCTAssertTrue(plateau.waitForExistence(timeout: 10))
        pair.tap()
        XCTAssertTrue(app.buttons["行き先を検索"].waitForExistence(timeout: 10))

        scene.tap()
        XCTAssertTrue(waitForCompleteSceneTiles(plateauTiles, minimum: 3), app.debugDescription)
        let initialViewport = plateauTiles.label
        app.pinch(withScale: 2.5, velocity: 1)
        XCTAssertTrue(waitForCompleteSceneTiles(plateauTiles, minimum: 1,
                                        differentFrom: initialViewport), app.debugDescription)
        shoot("plateau-regional-tiles-after-zoom")
        pair.tap()
        XCTAssertTrue(app.buttons["行き先を検索"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func sceneProgress(in app: XCUIApplication, matching name: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label ENDSWITH 'タイル'", name)).firstMatch
    }

    private func waitForCompleteSceneTiles(_ status: XCUIElement, minimum: Int,
                                   differentFrom: String? = nil) -> Bool {
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard status.exists else { return false }
            let label = status.label
            guard label != differentFrom else { return false }
            let counts = label.split { !$0.isNumber }.suffix(2).compactMap { Int($0) }
            return counts.count == 2 && counts[0] >= minimum && counts[0] == counts[1]
        }, object: status)
        return XCTWaiter.wait(for: [loaded], timeout: 80) == .completed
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

    func testWalkModeStartsFromCurrentLocationAutomatically() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let courseTab = app.buttons["散歩コース"]
        XCTAssertTrue(courseTab.waitForExistence(timeout: 15))
        courseTab.tap()

        XCTAssertTrue(app.staticTexts["現在地から"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["出発地を選ぶ"].exists)
        XCTAssertFalse(app.buttons["この距離で散歩を作る"].exists)
        XCTAssertFalse(app.sliders["散歩の距離"].exists)
        XCTAssertFalse(app.buttons["片道"].exists)

        // GPS state, enrollment and Regional API availability vary across simulators.
        // Walking mode should always show its state or a completed loop without another tap.
        let status = app.staticTexts["walk-status"]
        let loop = app.staticTexts["ぐるっと一周の散歩"]
        let feedback = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            status.exists || loop.exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [feedback], timeout: 10), .completed, app.debugDescription)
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
        let mapData = app.buttons["地図データ"]
        XCTAssertTrue(mapData.waitForExistence(timeout: 10))
        mapData.tap()
        XCTAssertTrue(app.switches["ベイク済み地面テクスチャ"].waitForExistence(timeout: 10))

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
