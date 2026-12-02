import XCTest
@testable import CarVista

final class CarPlayCompatibilityTests: XCTestCase {
    func testSupportedRanges() {
        XCTAssertTrue(CarPlayCompatibility.supported(version: "26.0", build: ""))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "27.2.1", build: "24B156"))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "27.3", build: "24C5037i"))
    }
    func testLaterBuildsAreNotMisidentifiedAsBetaOne() {
        XCTAssertFalse(CarPlayCompatibility.supported(version: "27.3", build: "24C5049d"))
        XCTAssertFalse(CarPlayCompatibility.supported(version: "27.3", build: ""))
        XCTAssertFalse(CarPlayCompatibility.supported(version: "27.4", build: "24C5037i"))
        XCTAssertFalse(CarPlayCompatibility.supported(version: "18.6", build: ""))
        XCTAssertFalse(CarPlayCompatibility.supported(version: "28.0", build: ""))
    }
    func testReleasesBeforeIOS26AreUnsupported() {
        for version in ["17.0", "17.7.2", "18.0", "18.6.2", "18.7.1", "25.0"] {
            XCTAssertFalse(CarPlayCompatibility.supported(version: version, build: ""))
        }
    }
    func testMalformedVersionsAreRejected() {
        for version in ["", "26.bad", "26..1", "26.-1", "27.3.0.1"] {
            XCTAssertFalse(CarPlayCompatibility.supported(version: version, build: "24C5037i"))
        }
    }
    func testSuccessRecordsOnlyShowCurrentVersionRange() {
        let reported = ["iOS 17.7.2", "18.7.1", "iOS 26.1", "27.2.1", "iOS 27.3 beta 1", "27.4"]
        XCTAssertEqual(reported.filter(CarPlayCompatibility.canDisplaySuccessRecord),
                       ["iOS 26.1", "27.2.1", "iOS 27.3 beta 1"])
    }
}
