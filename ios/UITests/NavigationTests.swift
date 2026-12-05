import XCTest

final class NavigationTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    func testSharedSectionOpensGallery() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        let shortcut = app.buttons["wallpaper.shared"]
        for _ in 0..<3 { if shortcut.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(shortcut.waitForExistence(timeout: 5))
        shortcut.tap()
        XCTAssertTrue(app.navigationBars["图库"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["当前无法连接后台。"].waitForExistence(timeout: 5))
        capture(app, "10-Shared-Gallery")
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    func testHomeAndOfflineWorkflow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 15))
        capture(app, "01-Home")
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 5))
        capture(app, "02-Wallpaper-NoCarRequired")
        app.tabBars.buttons["我的壁纸"].tap()
        XCTAssertTrue(app.navigationBars["我的壁纸"].waitForExistence(timeout: 5))
        capture(app, "03-History")
        app.buttons["history.tools"].tap()
        app.buttons["wallpaper.cache"].tap()
        XCTAssertTrue(app.navigationBars["CarPlay 壁纸缓存"].waitForExistence(timeout: 5))
        capture(app, "04-Cache")
        app.tabBars.buttons["图库"].tap()
        XCTAssertTrue(app.navigationBars["图库"].waitForExistence(timeout: 5))
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        capture(app, "05-Settings")
    }
    func testFirstLaunchGuide() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "NO", "-CarVistaOfflineCatalog"]
        app.launch()
        XCTAssertTrue(app.buttons["guide.done"].waitForExistence(timeout: 15))
        capture(app, "06-FirstLaunchGuide")
        app.buttons["guide.done"].tap()
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 5))
    }
    func testBackgroundWallpaperRecoveryOpensFromSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        let settings = app.tabBars.buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let recovery = app.buttons["后台壁纸补回"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        recovery.tap()
        XCTAssertTrue(app.navigationBars["后台壁纸补回"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["为什么需要补回"].exists)
        XCTAssertTrue(app.staticTexts["打开 App 时补回"].exists)
        XCTAssertTrue(app.staticTexts["长时间没打开 App 时补回"].exists)
        capture(app, "11-Background-Wallpaper-Recovery")

        let warning = app.staticTexts["想让后台补回生效，请不要上滑关闭 CarVista"]
        for _ in 0..<3 {
            if warning.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(warning.isHittable)

        let log = app.buttons["查看日志"]
        for _ in 0..<3 {
            if log.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(log.isHittable)
        log.tap()
        XCTAssertTrue(app.navigationBars["壁纸恢复日志"].waitForExistence(timeout: 5))
    }
    func testDiagnosticReportExportIsDisabledBeforeGeneration() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        let settings = app.tabBars.buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let diagnostics = app.buttons["检查与诊断"]
        for _ in 0..<3 {
            if diagnostics.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 5))
        diagnostics.tap()
        XCTAssertTrue(app.navigationBars["检查与诊断"].waitForExistence(timeout: 5))

        let export = app.buttons["导出报告"]
        for _ in 0..<4 {
            if export.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["生成诊断报告"].exists)
        XCTAssertTrue(export.exists)
        XCTAssertFalse(export.isEnabled)
    }
    func testCarPlayHomeRechecksAfterRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        let check = app.buttons["CarPlay 自检"]
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 15))
        for _ in 0..<6 {
            if check.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(check.isHittable)
        check.tap()
        XCTAssertTrue(app.navigationBars["CarPlay 自检"].waitForExistence(timeout: 5))
        let completed = NSPredicate { _, _ in
            app.staticTexts["目标壁纸目录可列出"].exists ||
                app.staticTexts["尚未确认可读取目标壁纸目录"].exists
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: completed, object: app)], timeout: 15)
        XCTAssertEqual(result, .completed)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 15))
        let status = app.descendants(matching: .any)["carplay.homeStatus"].firstMatch
        for _ in 0..<6 {
            if status.isHittable { break }
            app.swipeUp()
        }
        let refreshed = NSPredicate { _, _ in
            status.exists && (status.label.contains("已准备好") || status.label.contains("需要处理"))
        }
        let refreshResult = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: refreshed, object: status)], timeout: 15)
        XCTAssertEqual(refreshResult, .completed)
    }
    func testCarPlayRestartDialogCanBeCancelled() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 15))
        let restart = app.buttons["wallpaper.refresh"]
        for _ in 0..<6 {
            if restart.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(restart.isHittable)
        restart.tap()
        let dialog = app.alerts["重启 CarPlay"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertTrue(dialog.buttons["重启"].exists)
        dialog.buttons["取消"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dialog)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
    }
    func testMakerPresetsAndAdjustment() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        XCTAssertTrue(app.buttons["maker.adjust"].waitForExistence(timeout: 15))
        capture(app, "07-Maker-Photo")
        app.buttons["maker.adjust"].tap()
        XCTAssertTrue(app.navigationBars["裁剪"].waitForExistence(timeout: 5))
        app.buttons["crop.fineControls"].tap()
        let move = app.buttons["左边向右移动 1 像素"]
        XCTAssertTrue(move.waitForExistence(timeout: 10))
        move.tap()
        capture(app, "09-Adjustment")
        app.buttons["还原"].tap()
        app.buttons["确定"].tap()
        XCTAssertTrue(app.navigationBars["壁纸"].waitForExistence(timeout: 5))
    }
}
