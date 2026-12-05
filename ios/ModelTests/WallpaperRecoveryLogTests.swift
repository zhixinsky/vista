import Foundation
import XCTest
@testable import CarVista

final class WallpaperRecoveryLogTests: XCTestCase {
    @MainActor
    func testPendingRestartIsLimitedToTheSameUnexpiredCarPlaySession() {
        let now = Date()
        let session = CarPlayConnectionEvidence.Session(evidence: .accessory, identifier: "first")
        let reconnected = CarPlayConnectionEvidence.Session(evidence: .accessory, identifier: "second")
        let request = PendingCarPlayRecoveryRestart.Request(
            session: session, count: 2, runID: UUID(), expiresAt: now.addingTimeInterval(30)
        )
        XCTAssertTrue(request.matches(session, at: now))
        XCTAssertFalse(request.matches(reconnected, at: now))
        XCTAssertFalse(request.matches(session, at: now.addingTimeInterval(30)))
    }

    func testRestartPromptCountUsesOnlyConfirmedCustomRecoveries() {
        let mixed = RecoveryCheck(["repaired": 4, "customRestored": 1, "regeneratedRestored": 2])
        XCTAssertEqual(mixed.restoredCustomWallpaperCount, 3)
        XCTAssertEqual(RecoveryCheck(["repaired": 4]).restoredCustomWallpaperCount, 0)
    }

    func testRunIdentifiersSurviveReload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runID = UUID()
        let event = WallpaperRecoveryEvent(.background, .requested, runID: runID, earliest: Date())
        let log = WallpaperRecoveryLog(directory: directory)
        log.record(event)
        await log.flush()

        let reopened = WallpaperRecoveryLog(directory: directory)
        let events = try await reopened.snapshot()
        XCTAssertEqual(events.map(\.id), [event.id])
        XCTAssertEqual(events.first?.runID, runID)
        XCTAssertEqual(events.first?.kind, .requested)
    }

    func testExportUsesStructuredCacheResultsWithoutRawDiagnosticFields() throws {
        let check = RecoveryCheck([
            "status": "partial", "missing": 2, "repaired": 1, "failed": 1,
            "root": "/private/example/CarPlay", "message": "sensitive diagnostic"
        ])
        let runID = UUID()
        let events = [
            WallpaperRecoveryEvent(.background, .started, runID: runID),
            WallpaperRecoveryEvent(.background, .checked, runID: runID, check: check)
        ]
        let report = WallpaperRecoveryExport(events: events, appVersion: "test", iOSVersion: "test")
        let data = try JSONEncoder().encode(report)
        XCTAssertTrue(events[1].isFailure)
        XCTAssertEqual(report.summary.lastRepair?.runID, runID)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"repaired\":1"))
        XCTAssertFalse(json.contains("/private/example"))
        XCTAssertFalse(json.contains("sensitive diagnostic"))
    }

    func testExportIncludesCurrentBackgroundQueueState() throws {
        let runID = UUID()
        let earliest = Date(timeIntervalSince1970: 1_800_000_000)
        let event = WallpaperRecoveryEvent(.background, .requested, runID: runID, earliest: earliest)
        let queue = WallpaperBackgroundRefreshSnapshot(status: .available, hasPendingRequest: true,
                                                      earliestBeginDate: earliest, trackedRequestID: runID)
        let report = WallpaperRecoveryExport(events: [event], appVersion: "test", iOSVersion: "test",
                                             backgroundRefresh: queue)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let object = try JSONSerialization.jsonObject(with: encoder.encode(report)) as? [String: Any]
        let snapshot = try XCTUnwrap(object?["backgroundRefresh"] as? [String: Any])
        XCTAssertEqual(snapshot["status"] as? String, "available")
        XCTAssertEqual(snapshot["hasPendingRequest"] as? Bool, true)
        XCTAssertEqual(snapshot["trackedRequestID"] as? String, runID.uuidString)
        XCTAssertEqual(snapshot["earliestBeginDate"] as? String, ISO8601DateFormatter().string(from: earliest))
    }
}
