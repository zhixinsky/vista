import XCTest
@testable import CarVista

final class CarPlayCompatibilityTests: XCTestCase {
    func testSupportedRanges() {
        // Hotd0g carries 17.x and 18.x on its own.
        XCTAssertTrue(CarPlayCompatibility.supported(version: "17.0", build: ""))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "17.7.2", build: ""))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "18.0", build: ""))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "18.7.1", build: ""))
        // 26+ can also use worse_query; later releases have no upper bound.
        XCTAssertTrue(CarPlayCompatibility.supported(version: "26.0", build: ""))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "27.2.1", build: "24B156"))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "27.3", build: "24C5049d"))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "27.4", build: ""))
        XCTAssertTrue(CarPlayCompatibility.supported(version: "28.0", build: ""))
    }
    func testUnreleasedGenerationsAreUnsupported() {
        for version in ["16.7", "19.0", "25.0"] {
            XCTAssertFalse(CarPlayCompatibility.supported(version: version, build: ""))
        }
    }
    func testMalformedVersionsAreRejected() {
        for version in ["", "17.bad", "26..1", "26.-1", "27.3.0.1"] {
            XCTAssertFalse(CarPlayCompatibility.supported(version: version, build: "24C5037i"))
        }
    }
    func testSuccessRecordsShowEverySupportedVersion() {
        let reported = ["iOS 16.7", "iOS 17.7.2", "18.7.1", "iOS 26.1", "27.2.1",
                        "iOS 27.3 beta 1", "iOS 27.3", "27.4"]
        XCTAssertEqual(reported.filter(CarPlayCompatibility.canDisplaySuccessRecord),
                       ["iOS 17.7.2", "18.7.1", "iOS 26.1", "27.2.1",
                        "iOS 27.3 beta 1", "iOS 27.3", "27.4"])
    }
}
