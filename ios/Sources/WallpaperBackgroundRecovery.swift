// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import BackgroundTasks
import ExternalAccessory
import UIKit
import UserNotifications

enum CarPlayConnectionEvidence: String, Codable, Sendable {
    case accessory, screen, audio

    struct Session: Codable, Equatable, Sendable {
        let evidence: CarPlayConnectionEvidence
        let identifier: String
    }

    // An audio port identifier alone does not distinguish two separate connections.
    @MainActor private static var audioSessionID = UUID()
    @MainActor private static let screenProcessID = UUID()

    @MainActor
    static func audioDisconnected() {
        audioSessionID = UUID()
    }

    @MainActor
    static func currentSession() -> Session? {
        if let accessory = EAAccessoryManager.shared().connectedAccessories.first(where: { accessory in
            accessory.isConnected && accessory.protocolStrings.contains(where: { identifier in
                identifier.lowercased().split(separator: ".").contains("carplay")
            })
        }) {
            return Session(evidence: .accessory, identifier: String(accessory.connectionID))
        }

        if let screen = UIScreen.screens.first(where: { $0.traitCollection.userInterfaceIdiom == .carPlay }) {
            return Session(evidence: .screen, identifier: "\(screenProcessID):\(ObjectIdentifier(screen))")
        }

        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if let output = outputs.first(where: { $0.portType == .carAudio }) {
            return Session(evidence: .audio, identifier: "\(audioSessionID.uuidString):\(output.uid)")
        }
        return nil
    }
}

@MainActor
enum PendingCarPlayRecoveryRestart {
    struct Request: Codable {
        let session: CarPlayConnectionEvidence.Session
        let count: Int
        let runID: UUID
        let expiresAt: Date

        func matches(_ connection: CarPlayConnectionEvidence.Session, at date: Date) -> Bool {
            session == connection && date < expiresAt
        }
    }

    static let didChange = Notification.Name("CarVistaPendingCarPlayRecoveryRestartChanged")
    private static let key = "CarVistaPendingCarPlayRecoveryRestart"
    private static let notifiedKey = "CarVistaWallpaperRecoveryNotified"
    private static let notificationID = "carvista.wallpaper-recovery"
    private static let lastRestartKey = "CarVistaLastRequestedCarPlayRestart"
    private static let restartCooldown: TimeInterval = 90

    static func restartRequested() {
        UserDefaults.standard.set(Date(), forKey: lastRestartKey)
        clear()
    }

    @discardableResult
    static func record(check: RecoveryCheck, runID: UUID, connectedAtStart: CarPlayConnectionEvidence.Session?,
                       source: RecoverySource) -> Request? {
        let count = check.restoredCustomWallpaperCount
        guard count > 0 else { return nil }
        if let requested = UserDefaults.standard.object(forKey: lastRestartKey) as? Date,
           (0..<restartCooldown).contains(Date().timeIntervalSince(requested)) {
            WallpaperRecoveryLog.shared.record(.init(source, .signal, runID: runID,
                code: "restart_prompt_cooldown", count: count))
            return nil
        }
        guard let session = CarPlayConnectionEvidence.currentSession(),
              connectedAtStart == nil || connectedAtStart == session else {
            WallpaperRecoveryLog.shared.record(.init(source, .signal, runID: runID,
                code: "restart_prompt_unconfirmed", count: count))
            return nil
        }
        let outstanding = current()
        let request = Request(session: session, count: (outstanding?.count ?? 0) + count, runID: runID,
                              expiresAt: Date().addingTimeInterval(30 * 60))
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        UserDefaults.standard.set(data, forKey: key)
        WallpaperRecoveryLog.shared.record(.init(source, .signal, runID: runID,
            code: "restart_prompt_pending", count: count))
        NotificationCenter.default.post(name: didChange, object: nil)
        return request
    }

    static func notifyInBackground(_ request: Request?, source: RecoverySource) async {
        guard let request, UIApplication.shared.applicationState == .background else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard UIApplication.shared.applicationState == .background,
              current()?.runID == request.runID,
              !UserDefaults.standard.bool(forKey: notifiedKey) else { return }
        guard settings.authorizationStatus == .authorized ||
              settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral else {
            WallpaperRecoveryLog.shared.record(.init(source, .signal, runID: request.runID,
                code: "restart_notification_not_allowed", count: request.count))
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "CarPlay 壁纸已补回"
        content.body = "已补回 \(request.count) 张自定义壁纸。打开 CarVista，重启 CarPlay 使壁纸生效。"
        UserDefaults.standard.set(true, forKey: notifiedKey)
        do {
            try await center.add(UNNotificationRequest(identifier: notificationID, content: content, trigger: nil))
            if current() == nil { discardNotification() }
            WallpaperRecoveryLog.shared.record(.init(source, .signal, runID: request.runID,
                code: "restart_notification_requested", count: request.count))
        } catch {
            if current()?.session == request.session { UserDefaults.standard.removeObject(forKey: notifiedKey) }
            WallpaperRecoveryLog.shared.record(.init(source, .signal, runID: request.runID,
                code: "restart_notification_failed", count: request.count))
        }
    }

    static func current() -> Request? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let request = try? JSONDecoder().decode(Request.self, from: data) else { return nil }
        if request.expiresAt <= Date() {
            clear()
            return nil
        }
        guard let session = CarPlayConnectionEvidence.currentSession() else { return nil }
        guard request.matches(session, at: Date()) else {
            clear()
            return nil
        }
        return request
    }

    static func clear() {
        guard UserDefaults.standard.object(forKey: key) != nil else { return }
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: notifiedKey)
        discardNotification()
    }

    private static func discardNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [notificationID])
    }

    static func connectionChanged(audioDisconnected: Bool) {
        if audioDisconnected { CarPlayConnectionEvidence.audioDisconnected() }
        let session = CarPlayConnectionEvidence.currentSession()
        if session == nil || (audioDisconnected && session?.evidence == .audio) { clear() }
        else { _ = current() }
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

// Foreground checks, background checks and manual cache operations share this queue.
let wallpaperWorkQueue = DispatchQueue(label: "carvista.io", qos: .userInitiated)

@MainActor
final class WallpaperRecoveryAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        WallpaperBackgroundRecovery.shared.register()
        WallpaperConnectionRecovery.shared.start()
        return true
    }
}

@MainActor
final class WallpaperBackgroundRecovery {
    private struct TrackedRequest {
        let id: UUID
        let earliest: Date?
    }

    private struct PendingRequest: Sendable {
        let earliest: Date?
    }

    static let shared = WallpaperBackgroundRecovery()
    private let identifier = "local.carvista.wallpaper-refresh"
    private let requestIDKey = "CarVistaWallpaperRefreshRequestID"
    private let log = WallpaperRecoveryLog.shared
    private var registered = false
    private var checkingEligibility = false
    private var schedulingTask: Task<Void, Never>?
    private var launchCount = 0
    private var lastReportedPending: WallpaperBackgroundRefreshSnapshot?

    func register() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated { Self.shared.handle(refresh) }
        }
        if !registered {
            log.record(.init(.background, .schedulerError, code: "registration_failed"))
        }
    }

    func scheduleIfEligible() {
        guard CarPlayCompatibility.currentSystemSupportsWallpapers,
              registered, !checkingEligibility, schedulingTask == nil else { return }
        checkingEligibility = true
        wallpaperWorkQueue.async {
            let eligible = CCEngine.hasWallpaperRecoveryCopies()
            DispatchQueue.main.async {
                self.checkingEligibility = false
                if eligible { self.schedule() }
            }
        }
    }

    private var trackedRequest: TrackedRequest? {
        let defaults = UserDefaults.standard
        if let record = defaults.dictionary(forKey: requestIDKey),
           let id = (record["id"] as? String).flatMap(UUID.init(uuidString:)) {
            return TrackedRequest(id: id, earliest: record["earliest"] as? Date)
        }
        // Accept request identifiers saved by earlier versions.
        return defaults.string(forKey: requestIDKey).flatMap(UUID.init(uuidString:))
            .map { TrackedRequest(id: $0, earliest: nil) }
    }

    private func pendingRequest() async -> PendingRequest? {
        let identifier = self.identifier
        return await withCheckedContinuation { continuation in
            BGTaskScheduler.shared.getPendingTaskRequests { requests in
                let match = requests.first { $0.identifier == identifier }
                continuation.resume(returning: match.map { PendingRequest(earliest: $0.earliestBeginDate) })
            }
        }
    }

    func refreshSnapshot() async -> WallpaperBackgroundRefreshSnapshot {
        while true {
            await schedulingTask?.value
            let observedLaunchCount = launchCount
            let observedRequestID = trackedRequest?.id
            let pending = await pendingRequest()
            guard observedLaunchCount == launchCount, observedRequestID == trackedRequest?.id else { continue }
            return makeSnapshot(pending: pending)
        }
    }

    private func makeSnapshot(pending: PendingRequest?) -> WallpaperBackgroundRefreshSnapshot {
        let status: WallpaperBackgroundRefreshSnapshot.Status
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: status = .available
        case .denied: status = .denied
        case .restricted: status = .restricted
        @unknown default: status = .unknown
        }
        return .init(status: status, hasPendingRequest: pending != nil,
                     earliestBeginDate: pending?.earliest, trackedRequestID: trackedRequest?.id)
    }

    @discardableResult
    private func schedule() -> Task<Void, Never>? {
        guard registered else { return nil }
        if let schedulingTask { return schedulingTask }

        let task = Task {
            defer { schedulingTask = nil }
            while true {
                let observedLaunchCount = launchCount
                let pending = await pendingRequest()
                // A launch may have consumed the request while the query was in flight.
                guard observedLaunchCount == launchCount else { continue }
                reconcile(pending)
                return
            }
        }
        schedulingTask = task
        return task
    }

    private func reconcile(_ pending: PendingRequest?) {
        if let pending {
            let snapshot = makeSnapshot(pending: pending)
            if snapshot != lastReportedPending {
                log.record(.init(.background, .signal, runID: snapshot.trackedRequestID,
                                 code: "scheduler_pending_kept", earliest: pending.earliest))
                lastReportedPending = snapshot
            }
            return
        }

        lastReportedPending = nil
        if let tracked = trackedRequest {
            UserDefaults.standard.removeObject(forKey: requestIDKey)
            log.record(.init(.background, .signal, runID: tracked.id,
                             code: "scheduler_request_missing", earliest: tracked.earliest))
        }

        let runID = UUID()
        let earliest = Date().addingTimeInterval(15 * 60)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliest
        do {
            try BGTaskScheduler.shared.submit(request)
            UserDefaults.standard.set(["id": runID.uuidString, "earliest": earliest] as [String: Any],
                                      forKey: requestIDKey)
            log.record(.init(.background, .requested, runID: runID, earliest: earliest))
        } catch {
            let errorCode = (error as NSError).code
            log.record(.init(.background, .schedulerError, runID: runID,
                             code: "scheduler_\(errorCode)", earliest: earliest))
        }
    }

    private func handle(_ task: BGAppRefreshTask) {
        launchCount += 1
        let tracked = trackedRequest
        let startedAt = Date()
        let matchesTrackedRequest = tracked.map { $0.earliest.map { $0 <= startedAt } ?? true } ?? false
        let runID = (matchesTrackedRequest ? tracked?.id : nil) ?? UUID()
        if matchesTrackedRequest { UserDefaults.standard.removeObject(forKey: requestIDKey) }
        let budget = WallpaperRecoveryBudget()
        let connection = CarPlayConnectionEvidence.currentSession()
        let run = WallpaperRefreshRun(task, runID: runID, log: log)
        task.expirationHandler = {
            budget.cancel()
            WallpaperRecoveryLog.shared.record(.init(.background, .expired, runID: runID))
            Task { @MainActor in run.complete(false) }
        }
        log.record(.init(.background, .started, runID: runID,
                         code: UIApplication.shared.isProtectedDataAvailable ? nil : "protected_data_unavailable"))
        if !matchesTrackedRequest {
            log.record(.init(.background, .signal, runID: runID, code: "scheduler_unmatched_start"))
        }
        let nextRequest = schedule()
        let log = self.log
        wallpaperWorkQueue.async {
            let result = autoreleasepool {
                CCEngine.maintainWallpaperCache(inBackground: true, cancelled: budget.isCancelled) as? [String: Any] ?? [:]
            }
            let check = RecoveryCheck(result)
            let completed = !budget.isCancelled() && !check.isFailure
            log.record(.init(.background, .checked, runID: runID, check: check))
            Task { @MainActor in
                PendingCarPlayRecoveryRestart.record(check: check, runID: runID,
                    connectedAtStart: connection, source: .background)
                await self.notifyRestoration(check, runID: runID)
                await nextRequest?.value
                await log.flush()
                run.complete(completed && !budget.isCancelled())
                await log.flush()
            }
        }
    }

    private func notifyRestoration(_ check: RecoveryCheck, runID: UUID) async {
        let count = check.restoredWallpaperCount
        guard count > 0 else { return }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized ||
              settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral else {
            log.record(.init(.background, .signal, runID: runID,
                code: "recovery_notification_not_allowed", count: count))
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "CarPlay 壁纸已补回"
        content.body = "CarVista 已在后台补回 \(count) 个壁纸槽位。"
        let request = UNNotificationRequest(identifier: "carvista.background-recovery.\(runID.uuidString)",
                                            content: content, trigger: nil)
        do {
            try await center.add(request)
            log.record(.init(.background, .signal, runID: runID,
                code: "recovery_notification_requested", count: count))
        } catch {
            log.record(.init(.background, .signal, runID: runID,
                code: "recovery_notification_failed", ok: false, count: count))
        }
    }
}

@MainActor
private final class WallpaperRefreshRun {
    private var task: BGAppRefreshTask?
    private let runID: UUID
    private let log: WallpaperRecoveryLog

    init(_ task: BGAppRefreshTask, runID: UUID, log: WallpaperRecoveryLog) {
        self.task = task
        self.runID = runID
        self.log = log
    }

    func complete(_ success: Bool) {
        guard let task else { return }
        self.task = nil
        task.expirationHandler = nil
        log.record(.init(.background, .signal, runID: runID, code: "scheduler_finished", ok: success))
        task.setTaskCompleted(success: success)
    }
}

private final class WallpaperRecoveryBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let deadline = ProcessInfo.processInfo.systemUptime + 22
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled || ProcessInfo.processInfo.systemUptime >= deadline
    }
}

@MainActor
private final class WallpaperConnectionRecovery {
    static let shared = WallpaperConnectionRecovery()
    private let log = WallpaperRecoveryLog.shared
    private var observers: [NSObjectProtocol] = []
    private var connectedSources: Set<String> = []
    private var lastConnectionCheck: TimeInterval?
    private var recheck: Task<Void, Never>?
    private var recheckID: UUID?

    func start() {
        guard CarPlayCompatibility.currentSystemSupportsWallpapers, observers.isEmpty else { return }
        let center = NotificationCenter.default
        for (name, connected) in [(Notification.Name.EAAccessoryDidConnect, true),
                                  (.EAAccessoryDidDisconnect, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { notification in
                guard let accessory = notification.userInfo?[EAAccessoryKey] as? EAAccessory else { return }
                let source = "accessory_\(accessory.connectionID)"
                let confirmed = accessory.protocolStrings.contains { $0.lowercased().contains("carplay") }
                let code = connected ? "accessory_connected" : "accessory_disconnected"
                Task { @MainActor in
                    Self.shared.receive(source: source, code: code, connected: connected, confirmed: confirmed)
                }
            })
        }
        EAAccessoryManager.shared().registerForLocalNotifications()
        for (name, connected) in [(UIScreen.didConnectNotification, true),
                                  (UIScreen.didDisconnectNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    guard let screen = notification.object as? UIScreen else { return }
                    let source = "screen_\(ObjectIdentifier(screen))"
                    let isCarPlay = screen.traitCollection.userInterfaceIdiom == .carPlay
                    let code = connected ? "carplay_screen_connected" : "carplay_screen_disconnected"
                    Self.shared.receive(source: source, code: code, connected: connected, confirmed: isCarPlay)
                    if !isCarPlay {
                        WallpaperRecoveryLog.shared.record(.init(.connection, .signal,
                            code: connected ? "screen_connected" : "screen_disconnected"))
                    }
                }
            })
        }
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { notification in
            let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let wasConnected = previous?.outputs.contains(where: { $0.portType == .carAudio }) == true
            let connected = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
            guard connected != wasConnected else { return }
            let code = connected ? "audio_connected" : "audio_disconnected"
            Task { @MainActor in
                Self.shared.receive(source: "audio", code: code, connected: connected, confirmed: true)
            }
        })
    }

    private func receive(source: String, code: String, connected: Bool, confirmed: Bool) {
        guard confirmed || (!connected && connectedSources.contains(source)) else { return }
        log.record(.init(.connection, .signal, code: code))
        PendingCarPlayRecoveryRestart.connectionChanged(audioDisconnected: source == "audio" && !connected)
        if !connected {
            connectedSources.remove(source)
            if connectedSources.isEmpty {
                lastConnectionCheck = nil
                cancelRecheck(code: "connection_ended")
            }
            return
        }
        guard connectedSources.insert(source).inserted else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastConnectionCheck, now - lastConnectionCheck < 60 { return }
        lastConnectionCheck = now
        cancelRecheck(code: "connection_replaced")
        WallpaperBackgroundRecovery.shared.scheduleIfEligible()

        let followUpID = UUID()
        let deadline = now + 60
        let due = Date().addingTimeInterval(60)
        recheckID = followUpID
        log.record(.init(.connection, .requested, runID: followUpID, earliest: due))
        runCheck(id: UUID(), code: "connection_check")
        recheck = Task {
            do { try await Task.sleep(nanoseconds: 60_000_000_000) }
            catch { return }
            guard self.recheckID == followUpID else { return }
            self.recheck = nil
            self.recheckID = nil
            if ProcessInfo.processInfo.systemUptime - deadline > 120 {
                self.log.record(.init(.connection, .deferred, runID: followUpID, code: "recheck_missed"))
                return
            }
            self.runCheck(id: followUpID, code: "connection_recheck")
        }
    }

    private func cancelRecheck(code: String) {
        guard let recheckID else { return }
        recheck?.cancel()
        recheck = nil
        self.recheckID = nil
        log.record(.init(.connection, .deferred, runID: recheckID, code: code))
    }

    private func runCheck(id: UUID, code: String) {
        let budget = WallpaperRecoveryBudget()
        let connection = CarPlayConnectionEvidence.currentSession()
        let run = WallpaperConnectionRun()
        run.identifier = UIApplication.shared.beginBackgroundTask(withName: "CarVista CarPlay wallpaper check") { [weak run] in
            budget.cancel()
            WallpaperRecoveryLog.shared.record(.init(.connection, .expired, runID: id))
            Task { @MainActor in run?.finish() }
        }
        if run.identifier == .invalid && UIApplication.shared.applicationState == .background {
            log.record(.init(.connection, .deferred, runID: id, code: "no_background_time"))
            return
        }
        log.record(.init(.connection, .started, runID: id, code: code))
        let log = self.log
        wallpaperWorkQueue.async {
            let result = autoreleasepool {
                CCEngine.maintainWallpaperCache(inBackground: true, cancelled: budget.isCancelled) as? [String: Any] ?? [:]
            }
            let check = RecoveryCheck(result)
            log.record(.init(.connection, .checked, runID: id, code: code, check: check))
            Task { @MainActor in
                let request = PendingCarPlayRecoveryRestart.record(check: check, runID: id,
                    connectedAtStart: connection, source: .connection)
                await PendingCarPlayRecoveryRestart.notifyInBackground(request, source: .connection)
                await log.flush()
                run.finish()
            }
        }
    }
}

@MainActor
private final class WallpaperConnectionRun {
    var identifier = UIBackgroundTaskIdentifier.invalid

    func finish() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
