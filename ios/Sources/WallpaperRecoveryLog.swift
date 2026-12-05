// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum RecoverySource: String, Codable, Sendable {
    case foreground, background, connection, manual

    var label: String {
        switch self {
        case .foreground: return "前台"
        case .background: return "后台刷新"
        case .connection: return "连车信号"
        case .manual: return "手动操作"
        }
    }
}

enum RecoveryEventKind: String, Codable, Sendable {
    case requested, schedulerError, started, checked, expired, deferred, signal, operation
}

struct RecoveryCheck: Codable, Sendable {
    let status: String
    let present: Int?
    let missing: Int?
    let occupied: Int?
    let available: Int?
    let attempted: Int?
    let repaired: Int?
    let failed: Int?
    let missingSlots: [String]?
    let failureReasons: [String: Int]?
    let unlockedAfterRepair: Int?
    let pausedSlots: Int?
    let pauseUntil: Date?
    let regeneratedRestored: Int?
    let regeneratedFailed: Int?
    let customRestored: Int?

    init(_ result: [String: Any]) {
        status = result["status"] as? String ?? "unknown"
        present = result["present"] as? Int
        missing = result["missing"] as? Int
        occupied = result["occupied"] as? Int
        available = result["available"] as? Int
        attempted = result["attempted"] as? Int
        repaired = result["repaired"] as? Int
        failed = result["failed"] as? Int
        missingSlots = result["missingSlots"] as? [String]
        failureReasons = result["failureReasons"] as? [String: Int]
        unlockedAfterRepair = result["unlockedAfterRepair"] as? Int
        pausedSlots = result["pausedSlots"] as? Int
        pauseUntil = (result["pauseUntilEpoch"] as? Double).map { Date(timeIntervalSince1970: $0) }
        regeneratedRestored = result["regeneratedRestored"] as? Int
        regeneratedFailed = result["regeneratedFailed"] as? Int
        customRestored = result["customRestored"] as? Int
    }

    var isFailure: Bool {
        (regeneratedFailed ?? 0) > 0 || !["complete", "slots_changed", "suppressed", "restored", "no_target"].contains(status)
    }

    var hasRestoredWallpapers: Bool {
        restoredWallpaperCount > 0
    }

    var restoredWallpaperCount: Int {
        (repaired ?? 0) + (regeneratedRestored ?? 0)
    }

    var restoredCustomWallpaperCount: Int {
        (customRestored ?? 0) + (regeneratedRestored ?? 0)
    }

    var summary: String {
        var details: [String] = []
        if let regeneratedRestored, regeneratedRestored > 0 {
            details.append("已将 \(regeneratedRestored) 张匹配原始备份的壁纸恢复为自定义壁纸")
        }
        if let regeneratedFailed, regeneratedFailed > 0 {
            details.append("\(regeneratedFailed) 张原始壁纸未能恢复为自定义壁纸")
        }
        if details.isEmpty || status != "complete" { details.insert(cacheSummary, at: 0) }
        return details.joined(separator: "。")
    }

    private var cacheSummary: String {
        switch status {
        case "complete": return "缓存完整"
        case "slots_changed": return "槽位已有文件，已保留"
        case "suppressed":
            let count = pausedSlots.map { "\($0) 张壁纸仍暂停补回" } ?? "自动补回处于暂停期"
            guard let pauseUntil else { return count }
            return count + "，截至 " + pauseUntil.formatted(date: .abbreviated, time: .shortened)
        case "no_target": return "尚无已确认的壁纸容器"
        case "backend_unavailable": return "当前进程的缓存访问通道未就绪"
        case "target_unavailable": return "暂时无法确认壁纸容器"
        case "cache_unreadable": return "缓存暂时无法读取"
        case "no_backup": return "缺少可读取且通过校验的本地副本"
        case "directory_failed": return "无法重建缓存目录"
        case "backup_failed": return "预检未能保存恢复副本"
        case "restored", "partial", "write_failed", "expired":
            var result = missing.map { "缺失 \($0) 张，" } ?? ""
            result += "已补回并校验 \(repaired ?? 0) 张"
            if status == "expired" { result += "，执行时间已用完" }
            if let unlockedAfterRepair, unlockedAfterRepair > 0 { result += "，\(unlockedAfterRepair) 张未锁定" }
            if let pausedSlots, pausedSlots > 0 { result += "，另有 \(pausedSlots) 张仍暂停补回" }
            return result
        default: return "检查未返回结果"
        }
    }
}

struct WallpaperRecoveryEvent: Codable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let runID: UUID?
    let source: RecoverySource
    let kind: RecoveryEventKind
    let code: String?
    let earliest: Date?
    let ok: Bool?
    let count: Int?
    let check: RecoveryCheck?

    init(_ source: RecoverySource, _ kind: RecoveryEventKind, runID: UUID? = nil, code: String? = nil,
         earliest: Date? = nil, ok: Bool? = nil, count: Int? = nil, check: RecoveryCheck? = nil) {
        id = UUID()
        date = Date()
        self.source = source
        self.kind = kind
        self.runID = runID
        self.code = code
        self.earliest = earliest
        self.ok = ok
        self.count = count
        self.check = check
    }

    var isFailure: Bool {
        check?.isFailure == true || kind == .schedulerError || kind == .expired ||
            code == "recheck_missed" || code == "no_background_time" || ok == false
    }

    var summary: String {
        switch kind {
        case .requested: return source == .connection ? "已安排连车后约 60 秒复查" : "已提交后台刷新请求"
        case .schedulerError: return code == "registration_failed" ? "后台任务注册失败" : "后台刷新请求提交失败"
        case .started:
            if code == "connection_check" { return "连车后开始检查" }
            if code == "connection_recheck" { return "连车后开始复查" }
            return "检查开始"
        case .checked: return check?.summary ?? "检查结束"
        case .expired: return "系统结束了本次后台执行时间"
        case .deferred:
            switch code {
            case "connection_ended": return "CarPlay 已断开，取消复查"
            case "connection_replaced": return "检测到新的连接，重新安排复查"
            case "recheck_missed": return "错过连车复查，等待下一次检查"
            default: return "系统暂未提供执行时间，等待下一次检查"
            }
        case .signal:
            switch code {
            case "restart_prompt_accessory": return "已通过配件确认 CarPlay 连接，提示重启"
            case "restart_prompt_screen": return "已通过 CarPlay 屏幕确认连接，提示重启"
            case "restart_prompt_audio": return "已通过 CarPlay 音频路由确认连接，提示重启"
            case "restart_prompt_unconfirmed": return "未确认 CarPlay 连接，补回后未提示重启"
            case "restart_prompt_pending": return "当前 CarPlay 连接有补回壁纸，等待显示重启提示"
            case "restart_prompt_cooldown": return "已补回壁纸。刚执行过重启操作，本次未重复提示"
            case "restart_notification_not_allowed": return "未获得系统通知权限，保留 App 内重启提示"
            case "restart_notification_requested": return "已向 iOS 提交壁纸补回通知"
            case "restart_notification_failed": return "壁纸补回成功，系统通知提交失败"
            case "recovery_notification_not_allowed": return "壁纸已在后台补回，尚未获得系统通知权限"
            case "recovery_notification_requested": return "已向 iOS 提交后台补回通知"
            case "recovery_notification_failed": return "壁纸已在后台补回，系统通知提交失败"
            case "scheduler_pending_kept": return "系统队列已有后台请求，保留原预约"
            case "scheduler_request_missing": return "系统队列中已找不到上次提交的后台请求"
            case "scheduler_unmatched_start": return "后台任务已启动，未匹配到本地保存的请求"
            case "scheduler_finished": return ok == true ? "后台任务已向 iOS 报告成功" : "后台任务已向 iOS 报告未完成"
            case "carplay_screen_connected": return "检测到 CarPlay 屏幕接入"
            case "carplay_screen_disconnected": return "检测到 CarPlay 屏幕断开"
            case "restart_prompt_inactive": return "补回时界面不便提示重启"
            case "audio_connected": return "检测到 CarPlay 音频路由接入"
            case "audio_disconnected": return "检测到 CarPlay 音频路由断开"
            case "accessory_connected": return "检测到 CarPlay 配件接入"
            case "accessory_disconnected": return "检测到 CarPlay 配件断开"
            case "screen_connected": return "检测到外接屏幕接入，类型待确认"
            case "screen_disconnected": return "检测到外接屏幕断开，类型待确认"
            default: return "收到连接信号"
            }
        case .operation:
            let action: String
            switch code {
            case "apply": action = "应用壁纸"
            case "restore": action = "恢复备份"
            case "restore_defaults": action = "恢复默认壁纸"
            case "clear": action = "清空缓存"
            case "unlock": action = "解锁壁纸"
            case "repair": action = "手动补回"
            default: action = "壁纸操作"
            }
            let result = ok == true ? "完成" : "未完全完成"
            return action + result + (count.map { "（\($0) 张）" } ?? "")
        }
    }
}

final class WallpaperRecoveryLog: @unchecked Sendable {
    static let shared = WallpaperRecoveryLog()
    static let didWrite = Notification.Name("CarVistaWallpaperRecoveryLogDidWrite")
    private let queue = DispatchQueue(label: "carvista.recovery-log", qos: .utility)
    private let directory: URL
    private var pending: [WallpaperRecoveryEvent] = []
    private var savedEvents: [WallpaperRecoveryEvent]?
    private let eventLimit = 2_000
    private let byteLimit = 5_000_000
    private let retention: TimeInterval = 14 * 24 * 60 * 60

    private var file: URL { directory.appendingPathComponent("events.json") }

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WallpaperRecoveryLog", isDirectory: true)) {
        self.directory = directory
    }

    func record(_ event: WallpaperRecoveryEvent) {
        queue.async {
            self.pending.append(event)
            if self.pending.count > self.eventLimit { self.pending.removeFirst() }
            do {
                _ = try self.snapshotOnQueue()
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didWrite, object: nil) }
            }
            catch { NSLog("CarVista recovery log write deferred (%@)", (error as NSError).domain) }
        }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    func snapshot() async throws -> [WallpaperRecoveryEvent] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try self.snapshotOnQueue() }) }
        }
    }

    private func snapshotOnQueue() throws -> [WallpaperRecoveryEvent] {
        let saved: [WallpaperRecoveryEvent]
        if let savedEvents {
            saved = savedEvents
        } else {
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .millisecondsSince1970
                saved = try decoder.decode([WallpaperRecoveryEvent].self, from: Data(contentsOf: file))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                saved = []
            }
            savedEvents = saved
        }
        let cutoff = Date().addingTimeInterval(-retention)
        let retained = (saved + pending).filter { $0.date >= cutoff }.sorted { $0.date < $1.date }
        var events = Array(retained.suffix(eventLimit))
        guard !pending.isEmpty || events.count != saved.count else { return events }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var data = try encoder.encode(events)
        while data.count > byteLimit {
            events.removeFirst(max(1, events.count / 10))
            data = try encoder.encode(events)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        savedEvents = events
        pending.removeAll()
        return events
    }
}

struct WallpaperBackgroundRefreshSnapshot: Encodable, Equatable, Sendable {
    enum Status: String, Encodable, Sendable {
        case available, denied, restricted, unknown
    }

    let status: Status
    let hasPendingRequest: Bool
    let earliestBeginDate: Date?
    let trackedRequestID: UUID?
}

struct WallpaperRecoveryExport: Encodable, Sendable {
    struct Summary: Encodable, Sendable {
        let lastCheck: WallpaperRecoveryEvent?
        let lastBackgroundRun: Date?
        let lastRepair: WallpaperRecoveryEvent?
    }

    let formatVersion = 1
    let exportedAt = Date()
    let appVersion: String
    let iOSVersion: String
    let firstEventAt: Date?
    let lastEventAt: Date?
    let summary: Summary
    let backgroundRefresh: WallpaperBackgroundRefreshSnapshot?
    let events: [WallpaperRecoveryEvent]

    init(events: [WallpaperRecoveryEvent], appVersion: String, iOSVersion: String,
         backgroundRefresh: WallpaperBackgroundRefreshSnapshot? = nil) {
        self.events = events
        self.appVersion = appVersion
        self.iOSVersion = iOSVersion
        self.backgroundRefresh = backgroundRefresh
        firstEventAt = events.first?.date
        lastEventAt = events.last?.date
        summary = Summary(
            lastCheck: events.last { $0.kind == .checked },
            lastBackgroundRun: events.last { $0.source == .background && $0.kind == .started }?.date,
            lastRepair: events.last { $0.check?.hasRestoredWallpapers == true }
        )
    }

    func writeTemporaryFile() throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let date = exportedAt.formatted(.iso8601.year().month().day())
        let name = "CarVista-Recovery-\(date)-\(UUID().uuidString.prefix(8)).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try encoder.encode(self).write(to: url, options: .atomic)
        return url
    }
}
