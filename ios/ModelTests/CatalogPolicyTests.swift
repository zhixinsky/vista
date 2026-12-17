import XCTest
import UIKit
@testable import CarVista

final class CatalogPolicyTests: XCTestCase {
    func testAppDoesNotBundleLegacyWallpaperAssets() {
        let bundle = Bundle(for: WorkshopModel.self)
        XCTAssertNil(bundle.url(forResource: "BuiltinWallpapers", withExtension: nil))
        XCTAssertNil(UIImage(named: "Builtin0Preview", in: bundle, compatibleWith: nil))
    }
}
