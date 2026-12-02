// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import CarVista

@MainActor
final class RespringTests: XCTestCase {
    func testSimulatorDoesNotLoadRespringPayload() {
        #if targetEnvironment(simulator)
        let controller = RespringController()
        controller.start()
        XCTAssertFalse(controller.active)
        XCTAssertNil(controller.webView)
        controller.stop()
        controller.stop()
        XCTAssertFalse(controller.active)
        XCTAssertNil(controller.webView)
        #endif
    }
}
