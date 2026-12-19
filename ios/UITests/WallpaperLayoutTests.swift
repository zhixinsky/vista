import XCTest

final class WallpaperLayoutTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testWideThumbnailsCanSelectBothCarWallpaperPhotos() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerDualWallpaperUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        let light = app.buttons["maker.thumbnail.0"]
        let dark = app.buttons["maker.thumbnail.1"]
        let current = app.staticTexts["maker.currentPhoto"]
        XCTAssertTrue(dark.waitForExistence(timeout: 15))
        XCTAssertEqual(current.label, "浅色壁纸")
        dark.tap()
        XCTAssertEqual(current.label, "深色壁纸")
        light.tap()
        XCTAssertEqual(current.label, "浅色壁纸")
    }

    func testPreviewKeepsFixedRatioAndButtonsStayBelowIt() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        let preview = app.descendants(matching: .any)["maker.preview"].firstMatch
        let crop = app.buttons["maker.adjust"]
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
        XCTAssertTrue(crop.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(preview.frame.width, 0)
        XCTAssertEqual(preview.frame.width / preview.frame.height, 16.0 / 9.0, accuracy: 0.04)
        XCTAssertGreaterThanOrEqual(crop.frame.minY, preview.frame.maxY)
        XCTAssertTrue(crop.isHittable)
        crop.tap()
        XCTAssertTrue(app.navigationBars["裁剪"].waitForExistence(timeout: 5))
    }

    func testReturningToTopKeepsHeaderAndControlsReachable() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        XCTAssertTrue(app.buttons["maker.adjust"].waitForExistence(timeout: 15))
        app.swipeUp()
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["让你的 CarPlay 焕然一新"].isHittable)
        XCTAssertTrue(app.buttons["maker.adjust"].isHittable)
        app.buttons["maker.adjust"].tap()
        XCTAssertTrue(app.navigationBars["裁剪"].waitForExistence(timeout: 5))
    }
}
