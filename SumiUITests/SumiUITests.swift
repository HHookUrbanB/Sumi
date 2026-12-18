//
//  SumiUITests.swift
//  SumiUITests
//

import XCTest

final class SumiUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testAccountEditorValidationAndCancellation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()

        openSettings(in: app)
        tapAddAccount(in: app)
        let save = app.buttons["保存"]
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        app.buttons["信用"].tap()
        app.textFields["账户名称"].tap()
        app.textFields["账户名称"].typeText("测试花呗")
        XCTAssertTrue(save.isEnabled)
        app.buttons["取消"].tap()
        XCTAssertFalse(app.staticTexts["测试花呗"].exists)
    }

    @MainActor
    func testAccountTypeMappingsSaveOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        openSettings(in: app)

        let samples = [("现金储蓄", "测试现金"), ("信用", "测试白条"), ("理财", "测试基金"), ("储值", "测试八达通")]
        for (type, name) in samples {
            tapAddAccount(in: app)
            app.buttons[type].tap()
            app.textFields["账户名称"].tap()
            app.textFields["账户名称"].typeText(name)
            app.buttons["保存"].tap()
            XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3), "editor closed after saving \(name)")
            // New rows are inserted just above "添加账户", which may sit near the
            // top edge after scrolling to it, so look upward first, then down.
            let saved = app.staticTexts[name]
            for _ in 0..<3 where !(saved.exists && saved.isHittable) { app.swipeDown() }
            for _ in 0..<6 where !(saved.exists && saved.isHittable) { app.swipeUp() }
            XCTAssertTrue(saved.waitForExistence(timeout: 2), "saved account \(name) is listed")
        }
    }

    @MainActor
    func testStatisticsDrilldownEditCancelAndSave() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--synthetic-fixture"]
        app.launch()

        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.staticTexts["¥191.34"].waitForExistence(timeout: 3), "stats step 1")

        let categoryButton = app.buttons["statistics-category-00000000-0000-0000-0000-000000000301"]
        XCTAssertTrue(categoryButton.waitForExistence(timeout: 2), "stats step 2")
        // Scroll only as far as needed: a tap on a still-decelerating scroll
        // view just stops the scroll and does not reach the button.
        scrollToHittable(categoryButton, in: app)
        categoryButton.tap()
        // The drill-down link appears between the chart and the category list,
        // which may be above the visible area after scrolling to the list.
        let drilldown = app.buttons["查看此分类的交易"]
        for _ in 0..<4 where !(drilldown.exists && drilldown.isHittable) { app.swipeDown() }
        XCTAssertTrue(drilldown.waitForExistence(timeout: 2), "stats step 3")
        drilldown.tap()
        XCTAssertTrue(app.staticTexts["测试咖啡店"].waitForExistence(timeout: 2), "stats step 4")

        app.staticTexts["测试咖啡店"].tap()
        app.buttons["编辑"].tap()
        let firstMerchant = app.textFields["商家或对方"]
        scrollToHittable(firstMerchant, in: app)
        firstMerchant.tap()
        firstMerchant.typeText("-不应保存")
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 2), "stats step 5")

        app.buttons["编辑"].tap()
        let merchant = app.textFields["商家或对方"]
        scrollToHittable(merchant, in: app)
        XCTAssertEqual(merchant.value as? String, "测试咖啡店")
        replaceText(in: merchant, with: "测试咖啡店已编辑")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 2), "stats step 6")
        app.buttons["编辑"].tap()
        let savedMerchant = app.textFields["商家或对方"]
        scrollToHittable(savedMerchant, in: app)
        XCTAssertEqual(savedMerchant.value as? String, "测试咖啡店已编辑")
        app.buttons["取消"].tap()

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["测试咖啡店已编辑"].waitForExistence(timeout: 2), "stats step 7")
        XCTAssertTrue(app.navigationBars["餐饮"].exists, "stats step 8")
    }

    @MainActor
    func testTransactionDeleteCanBeCancelled() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--synthetic-fixture"]
        app.launch()

        app.tabBars.buttons["明细"].tap()
        let transaction = app.staticTexts["测试咖啡店"]
        XCTAssertTrue(transaction.waitForExistence(timeout: 3))
        transaction.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["删除这笔交易？"].waitForExistence(timeout: 2))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(transaction.waitForExistence(timeout: 2))
    }

    @MainActor
    func testDuplicateTransactionCancelThenSaveOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--synthetic-fixture"]
        app.launch()

        app.tabBars.buttons["明细"].tap()
        app.staticTexts["测试咖啡店"].tap()
        app.buttons["复制"].tap()
        XCTAssertTrue(app.navigationBars["复制为新记录"].waitForExistence(timeout: 2))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 2))

        app.buttons["复制"].tap()
        let ledger = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "账本,")).firstMatch
        scrollToHittable(ledger, in: app)
        ledger.tap()
        app.buttons["旅行账本"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分类, 暂不分类")).firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["切换账本后已清空原分类，请从新账本自己的分类中重新选择，或暂存为未分类。"].exists)
        let merchant = app.textFields["商家或对方"]
        scrollToHittable(merchant, in: app)
        replaceText(in: merchant, with: "测试咖啡店副本")
        app.buttons["保存"].tap()

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["测试咖啡店"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["测试咖啡店副本"].waitForExistence(timeout: 2))
        app.staticTexts["测试咖啡店副本"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["transaction-ledger-00000000-0000-0000-0000-000000000102"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["transaction-category-00000000-0000-0000-0000-000000000301"].exists)
    }

    @MainActor
    func testSharedExpensePartialReceiptsEndToEnd() throws {
        let app = XCUIApplication()
        let storeToken = "settlement-\(UUID().uuidString)"
        app.launchEnvironment["SUMI_UI_TEST_STORE_TOKEN"] = storeToken
        app.launchArguments = ["--ui-testing", "--ui-testing-disk", "--reset-ui-test-store", "--synthetic-fixture", "--enable-settlements"]
        app.launch()

        let entry = app.buttons["settlements-entry"]
        scrollToHittable(entry, in: app)
        entry.tap()
        app.buttons["新建"].tap()

        app.textFields["settlement-title"].tap()
        app.textFields["settlement-title"].typeText("合成 AA 晚餐")
        app.textFields["settlement-total"].tap()
        app.textFields["settlement-total"].typeText("300")
        app.textFields["settlement-personal"].tap()
        app.textFields["settlement-personal"].typeText("150")
        app.buttons["保存"].tap()

        let item = app.staticTexts["合成 AA 晚餐"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
        let outstanding = app.staticTexts["settlement-outstanding"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 2))
        XCTAssertTrue(outstanding.label.contains("150.00"))

        app.buttons["settlement-receive"].tap()
        let receipt = app.textFields["settlement-receipt-amount"]
        receipt.tap()
        receipt.typeText("50")
        app.buttons["保存"].tap()
        XCTAssertTrue(outstanding.waitForExistence(timeout: 2))
        XCTAssertTrue(outstanding.label.contains("100.00"))

        app.buttons["settlement-receive"].tap()
        app.textFields["settlement-receipt-amount"].tap()
        app.textFields["settlement-receipt-amount"].typeText("100")
        app.buttons["保存"].tap()
        XCTAssertTrue(outstanding.waitForExistence(timeout: 2))
        XCTAssertTrue(outstanding.label.contains("0.00"))
        XCTAssertFalse(app.buttons["settlement-receive"].exists)

        app.terminate()
        app.launchArguments = ["--ui-testing", "--ui-testing-disk", "--synthetic-fixture", "--enable-settlements"]
        app.launch()
        let restoredEntry = app.buttons["settlements-entry"]
        scrollToHittable(restoredEntry, in: app)
        restoredEntry.tap()
        XCTAssertTrue(app.staticTexts["合成 AA 晚餐"].waitForExistence(timeout: 3))
        app.staticTexts["合成 AA 晚餐"].tap()
        let restoredOutstanding = app.staticTexts["settlement-outstanding"]
        XCTAssertTrue(restoredOutstanding.waitForExistence(timeout: 2))
        XCTAssertTrue(restoredOutstanding.label.contains("0.00"))
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }

    /// Clears a text field without relying on the edit menu, then types `text`.
    @MainActor
    private func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        field.typeText(text)
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        app.tabBars.buttons["更多"].tap()
        let settings = app.buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
    }

    /// Expands the "账户 · N" group if needed and taps its "添加账户" row.
    @MainActor
    private func tapAddAccount(in app: XCUIApplication) {
        let addAccount = app.buttons["添加账户"]
        if !addAccount.exists {
            let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "账户 ·")).firstMatch
            scrollToHittable(group, in: app)
            group.tap()
        }
        scrollToHittable(addAccount, in: app)
        addAccount.tap()
    }

    @MainActor
    private func scrollToHittable(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists, "Expected element to exist after scrolling")
        XCTAssertTrue(element.isHittable, "Expected element to be hittable after scrolling")
    }
}
