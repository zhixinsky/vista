import XCTest

final class WallpaperLayoutTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testWallpaperToolbarCanBindWithoutSelectingPhoto() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-CarVistaOfflineCatalog"]
        app.launch()
        let binding = app.buttons["maker.bindCar"]
        XCTAssertTrue(binding.waitForExistence(timeout: 15))
        XCTAssertFalse(app.navigationBars["壁纸"].exists)
        binding.tap()
        XCTAssertTrue(app.navigationBars["绑定车机"].waitForExistence(timeout: 5))
    }

    func testPreviewControlsCanSelectBothCarWallpaperPhotos() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerDualWallpaperUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        let light = app.buttons["maker.wallpaper.light"]
        let dark = app.buttons["maker.wallpaper.dark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["maker.addCarPhoto"].exists)
        XCTAssertTrue(light.isSelected)
        dark.tap()
        XCTAssertTrue(dark.isSelected)
        XCTAssertFalse(light.isSelected)
        light.tap()
        XCTAssertTrue(light.isSelected)
    }

    func testSingleOrdinaryPhotoCanOpenSecondPhotoPicker() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        let add = app.buttons["maker.addCarPhoto"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        XCTAssertTrue(app.navigationBars["图库"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["图库"].buttons["相册"].exists)
    }

    func testPreviewKeepsFixedRatioAndButtonsStayBelowIt() {
        let app = XCUIApplication()
        app.launchArguments = ["-CCGuideSeen", "YES", "-MakerUITestFixture", "-CarVistaOfflineCatalog"]
        app.launch()
        let preview = app.descendants(matching: .any)["maker.preview"].firstMatch
        let output = app.staticTexts["maker.output"]
        let crop = app.buttons["maker.adjust"]
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
        XCTAssertTrue(crop.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(preview.frame.width, 0)
        XCTAssertEqual(preview.frame.width / preview.frame.height, 16.0 / 9.0, accuracy: 0.04)
        XCTAssertGreaterThanOrEqual(output.frame.minY, preview.frame.maxY)
        XCTAssertEqual(output.frame.maxX, preview.frame.maxX, accuracy: 2)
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
