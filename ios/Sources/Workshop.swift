// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import PhotosUI
import ImageIO
import Network
import Security
import CryptoKit

@main
struct CarVistaApp: App {
    @UIApplicationDelegateAdaptor(WallpaperRecoveryAppDelegate.self) private var recoveryDelegate
    @StateObject private var model = WorkshopModel()
    @StateObject private var updates = AppUpdates.shared
    @StateObject private var recoveryRestartController = RespringController()
    @State private var startedServices = false
    @State private var showRecoveryRestart = false
    @State private var recoveredWallpaperCount = 0
    @State private var recoveryRestartSession: CarPlayConnectionEvidence.Session?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("CarWallpaperBoundCar") private var wallpaperCar = ""
    var body: some Scene {
        WindowGroup {
            CanvasHomeView()
                .modifier(CarPlayRestartPrompt(
                    isPresented: $showRecoveryRestart,
                    controller: recoveryRestartController,
                    message: "已补回 \(recoveredWallpaperCount) 张自定义壁纸。请重启 CarPlay 使壁纸生效，期间可能短暂黑屏。",
                    canRestart: {
                        guard let recoveryRestartSession else { return false }
                        return CarPlayConnectionEvidence.currentSession() == recoveryRestartSession
                    }
                ))
                .environmentObject(model)
                .task { CatalogLibrary.removeLegacyLists() }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    let previous = wallpaperCar
                    do {
                        let current = try await ServiceClient.shared.currentWallpaperCar(previous: UUID(uuidString: previous))
                        if !Task.isCancelled, wallpaperCar == previous { wallpaperCar = current ?? "" }
                    } catch {
                        // Retain the last known binding while offline.
                    }
                }
                .task(id: scenePhase == .active ? wallpaperCar : nil) {
                    guard scenePhase == .active else { return }
                    repeat {
                        await CarWallpaperOutbox.shared.flush(car: UUID(uuidString: wallpaperCar))
                        do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                    } while !Task.isCancelled
                }
                .onCompatibleChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        WallpaperBackgroundRecovery.shared.scheduleIfEligible()
                        model.maintainCacheSilently()
                        offerPendingRecoveryRestart()
                        model.refreshHomeCarPlayStatus()
                        let firstActivation = !startedServices
                        startedServices = true
                        Task {
                            if firstActivation { await ServiceClient.shared.startup() }
                            await updates.check(automatically: true)
                        }
                    } else if phase == .background {
                        WallpaperBackgroundRecovery.shared.scheduleIfEligible()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: PendingCarPlayRecoveryRestart.didChange)) { _ in
                    offerPendingRecoveryRestart()
                }
                .onCompatibleChange(of: model.busy) { _, busy in
                    if !busy { offerPendingRecoveryRestart() }
                }
                .onCompatibleChange(of: showRecoveryRestart) { _, showing in
                    if !showing { offerPendingRecoveryRestart() }
                }
                .sheet(isPresented: $updates.showPrompt, onDismiss: offerPendingRecoveryRestart) {
                    CompatibleNavigation { AppUpdateView(prompted: true) }
                }
        }
    }

    @MainActor
    private func offerPendingRecoveryRestart() {
        if showRecoveryRestart {
            if CarPlayConnectionEvidence.currentSession() != recoveryRestartSession { showRecoveryRestart = false }
            return
        }
        guard model.supportsCarPlaySystem, UIApplication.shared.applicationState == .active, !updates.showPrompt, !model.busy,
              let request = PendingCarPlayRecoveryRestart.current() else { return }
        recoveryRestartSession = request.session
        recoveredWallpaperCount = request.count
        PendingCarPlayRecoveryRestart.clear()
        showRecoveryRestart = true
        WallpaperRecoveryLog.shared.record(.init(.foreground, .signal, runID: request.runID,
            code: "restart_prompt_\(request.session.evidence.rawValue)", count: request.count))
    }
}

struct WallpaperTarget: Identifiable {
    let raw: [String: Any]
    var id: String { raw["path"] as? String ?? "" }
    var name: String { raw["name"] as? String ?? "" }
    var mode: String { raw["mode"] as? String ?? "未知" }
    var width: Int { raw["width"] as? Int ?? 0 }
    var height: Int { raw["height"] as? Int ?? 0 }
    var missing: Bool { raw["missing"] as? Bool == true }
    var repairable: Bool { missing && (raw["repairable"] as? Bool == true) }
    var editable: Bool { !missing && !creatable && WallpaperStorage.validSize(width: width, height: height) }
    var creatable: Bool { raw["create"] as? Bool == true }
    var status: String { raw["status"] as? String ?? (editable ? "可替换" : "暂时无法读取，请重新查找") }
    // Cache names differ by generation (Blue-Dark-1, 2024BlueDynamic-Dark-11, or
    // 2022ColorDynamic-Dark with no number at all), so read the group as everything
    // between the prefix and the appearance instead of assuming a known colour word.
    var cacheColor: String? {
        var body = name.lowercased()
        guard body.hasSuffix(".cpbitmap"), body.hasPrefix("carwallpaper") else { return nil }
        body.removeFirst("carwallpaper".count)
        body.removeLast(".cpbitmap".count)
        let parts = body.split(separator: "-")
        var end = parts.count
        if end > 0, Int(parts[end - 1]) != nil { end -= 1 }
        guard end >= 2, ["dark", "light"].contains(String(parts[end - 1])) else { return nil }
        return parts[..<(end - 1)].joined(separator: "-")
    }
}

struct CarPlayCacheSummary {
    let wallpaperCount: Int
    let colorCount: Int

    init(files: [WallpaperTarget]) {
        let colors = files.filter(\.editable).compactMap(\.cacheColor)
        wallpaperCount = colors.count
        colorCount = Set(colors).count
    }
}

@MainActor
final class WorkshopModel: ObservableObject {
    private static let lastSelfCheckKey = "CarVistaLastSelfCheckDate"
    @Published var targets: [WallpaperTarget] = []
    @Published var selfCheckResult: [String: Any]?
    @Published private(set) var selfCheckDate: Date?
    @Published private(set) var lastSelfCheckDate: Date?
    @Published var selfChecking = false
    @Published private(set) var homeCacheSummary: CarPlayCacheSummary?
    @Published private(set) var homeCacheCheckFinished = false
    @Published private(set) var channelProbe: [String: Any]?
    @Published private(set) var channelProbeRunning = false
    private var channelProbedAt: Date?
    private var homeCacheCheckQueued = false

    func runSelfCheck() {
        guard !busy, !selfChecking else { return }
        guard supportsCarPlaySystem else {
            selfCheckResult = ["ok": false, "message": accessPreparationMessage]
            recordSelfCheckCompletion()
            refreshHomeCarPlayStatus()
            return
        }
        selfChecking = true
        selfCheckResult = nil
        let started = ProcessInfo.processInfo.systemUptime
        work({ CCEngine.selfCheck() as? [String: Any] ?? [:] }) { result in
            let remaining = max(0, 3.0 - (ProcessInfo.processInfo.systemUptime - started))
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) {
                self.selfCheckResult = result
                self.recordSelfCheckCompletion()
                self.selfChecking = false
                self.targets = (result["files"] as? [[String: Any]] ?? []).map { WallpaperTarget(raw: $0) }
                self.root = result["root"] as? String ?? ""
                self.issues = result["issues"] as? [String] ?? []
                self.message = result["message"] as? String ?? "自检未返回说明，请导出诊断报告。"
                self.refreshHomeCarPlayStatus()
                if result["ok"] as? Bool == true {
                    self.lastCacheMaintenance = nil
                    self.maintainCacheSilently()
                }
            }
        }
    }

    private func recordSelfCheckCompletion() {
        let date = Date()
        UserDefaults.standard.set(date, forKey: Self.lastSelfCheckKey)
        lastSelfCheckDate = date
        selfCheckDate = date
    }

    @Published var lastRepairSummary = ""
    @Published var history: [SavedWallpaper] = []
    @Published var backups: [[String: Any]] = []
    @Published var busy = false
    @Published var message = "请连接车机，在 CarPlay 设置里切换内置图片壁纸，然后返回这里扫描。"
    @Published var issues: [String] = []
    @Published var root = ""
    enum DiagnosticReportState {
        case idle, generating, ready(URL), failed
    }
    @Published private(set) var diagnosticReport: DiagnosticReportState = .idle
    @Published var generationProgress = 0.0
    @Published var photoDownloadUnlocked = false
    @Published var lastDetectedWallpaperSize: CGSize?
    @Published private(set) var lastScanSummary: String?
    @Published private(set) var lastApplySummary: String?
    @Published private(set) var lastUnlockSummary: String?
    let group = CCEngine.appGroup()
    var supportsCarPlaySystem: Bool {
        CarPlayCompatibility.currentSystemSupportsWallpapers
    }
    var hasAppGroup: Bool {
        !group.isEmpty && FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
    }
    // Two channels only: worse_query (needs an App Group *and* a system it still
    // answers on) and Hotd0g (needs neither). The App Group is a precondition of
    // the first, not a channel of its own.
    var worseQueryAvailable: Bool { hasAppGroup && CCEngine.worseQuerySupported() }
    var hotd0gRequiresCarrier: Bool {
        if let required = hotd0gReport?["carrierRequired"] as? NSNumber { return required.boolValue }
        return CarPlayCompatibility.currentHotd0gRequiresCarrier
    }
    var hasAccessBackend: Bool { supportsCarPlaySystem && CCEngine.accessAvailable() }
    var accessPreparationMessage: String {
        guard supportsCarPlaySystem else { return CarPlayCompatibility.wallpaperSupportRequirement }
        if hasAppGroup && !CCEngine.worseQuerySupported() {
            let requirement = hotd0gRequiresCarrier
                ? "FileProvider 载体是否可用以自检为准。"
                : "当前系统无需 FileProvider 载体，以目标目录授权探测为准。"
            return "App Group 已声明，但当前系统不使用 worse_query；写入会走 Hotd0g，" + requirement
        }
        if hasAppGroup { return "App Group 已声明，但系统未返回对应容器，请检查签名配置。" }
        if CCEngine.accessAvailable() {
            return "当前安装没有 App Group，写入会走 Hotd0g 通道。这条通道依赖已公开的漏洞，系统更新后可能失效，以自检结论为准。"
        }
        return "当前安装既没有可用的 App Group，也没有可用的 Hotd0g 通道。请换用提供 App Group 的签名方式，或根据自检中的 Hotd0g 失败原因处理后重试。"
    }
    var accessChannelStatus: String {
        if worseQueryAvailable { return "App Group + worse_query" }
        guard let probe = hotd0gReport else { return CCEngine.accessChannel() }
        if probe["ok"] as? Bool == true {
            return (probe["standby"] as? Bool) == true ? "Hotd0g（握手可用，最近一次写入失败）" : "Hotd0g（握手可用）"
        }
        let stage = probe["stage"] as? String ?? ""
        let error = (probe["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (probe["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ""
        return "Hotd0g 不可用" + (stage.isEmpty ? "" : "（\(stage)）") + (error.isEmpty ? "" : "：\(error)")
    }
    // The home card answers "can this install write at all" before the user opens
    // the self-check, so it reads the newest probe it can find.
    private var hotd0gReport: [String: Any]? {
        (selfCheckResult?["hotd0g"] as? [String: Any]) ?? channelProbe
    }
    // nil while nothing has reported yet, so the card can say 检测中 instead of
    // guessing. A working worse_query needs no probe at all, and an install with
    // no channel at all is a verdict, not something still being measured.
    var accessChannelUsable: Bool? {
        guard supportsCarPlaySystem, hasAccessBackend else { return false }
        if worseQueryAvailable { return true }
        guard let report = hotd0gReport else { return nil }
        return report["ok"] as? Bool
    }
    // A refused path grant names the step that failed. The handshake verdict
    // alone cannot separate a missing FileProvider carrier from a refused
    // socket, so keep the last one where the self-check can show it.
    var hotd0gFailureDetail: String? {
        guard !worseQueryAvailable else { return nil }
        let failure = selfCheckResult?["hotd0gFailure"] as? String ?? ""
        // 容器已定位后，目标缓存不存在是等待车机生成壁纸的正常状态，不再误报为授权失败。
        if !root.isEmpty, failure.contains("NSCocoaErrorDomain 260") { return nil }
        return failure.isEmpty ? nil : failure
    }
    var accessChannelName: String {
        guard supportsCarPlaySystem else { return "当前系统不支持" }
        return worseQueryAvailable ? "worse_query" : "Hotd0g"
    }
    var accessChannelDetail: String {
        guard supportsCarPlaySystem else { return accessPreparationMessage }
        if worseQueryAvailable { return "已声明 App Group，写入通过 worse_query 取得沙盒授权。" }
        let staleGroup = hasAppGroup ? "App Group 已声明，但当前系统不使用 worse_query；" : ""
        guard let report = hotd0gReport else { return staleGroup + "正在探测 Hotd0g 通道…" }
        let stage = report["stage"] as? String ?? ""
        let error = (report["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (report["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ""
        if report["ok"] as? Bool == true {
            let ms = (report["ms"] as? NSNumber)?.intValue ?? 0
            // Standing down keeps the last handshake verdict and carries the
            // failure beside it, so the card must not read it as a fresh success.
            let note = (report["standby"] as? Bool) == true && !error.isEmpty
                ? "；最近一次写入授权失败（\(error)），30 秒内不再重试" : ""
            let refused = note.isEmpty ? hotd0gFailureDetail.map { "；最近一次授权失败（\($0)）" } ?? "" : ""
            let routeNote = (report["route"] as? String) == "direct-bookmark-no-carrier"
                ? "（普通 bookmark，无需 FileProvider 载体）" : ""
            return staleGroup + "Hotd0g 握手与目标目录授权均通过" + routeNote + (ms > 0 ? "（\(ms) ms）" : "")
                + "，写入依赖系统 sandbox extension" + note + refused + "。"
        }
        return staleGroup + "Hotd0g 探测未通过" + (stage.isEmpty ? "" : "（\(stage)）") + (error.isEmpty ? "。" : "：\(error)")
    }
    // One probe per activation is enough; the bridge caches its own verdict too.
    // An App Group installs still need this probe when worse_query is gone.
    func probeAccessChannel() {
        guard !channelProbeRunning, !selfChecking, !worseQueryAvailable else { return }
        if let channelProbedAt, Date().timeIntervalSince(channelProbedAt) < 60 { return }
        guard hasAccessBackend else { return }
        channelProbeRunning = true
        queue.async {
            let report = CCEngine.hotd0gProbe(false) as? [String: Any] ?? [:]
            DispatchQueue.main.async {
                self.channelProbe = report
                self.channelProbedAt = Date()
                self.channelProbeRunning = false
            }
        }
    }
    // Hotd0g adds no entitlement of its own, but the voice service compares the
    // caller's application-identifier with its bundle id. A re-signed build
    // whose App ID points elsewhere is refused at connect, so show the pair.
    var signingMatches: Bool? {
        guard let signing = selfCheckResult?["signing"] as? [String: Any] else { return nil }
        return (signing["matchesBundle"] as? NSNumber)?.boolValue
    }
    // The bundle id already carries the team prefix, so the identity the system
    // derives is TEAM.TEAM.bundle-id. The pair still looks consistent, which is
    // why this needs its own sentence instead of a bare "不匹配".
    var signingBundleRepeatsTeam: Bool {
        guard let signing = selfCheckResult?["signing"] as? [String: Any] else { return false }
        return (signing["bundleRepeatsTeam"] as? NSNumber)?.boolValue == true
    }
    // What a re-sign should put in its bundle-id field: the identifier part of the
    // App ID this build was signed under. The signer expands it back into
    // TEAMID.<value>, which is the whole point. A wildcard has no identifier part,
    // so there is nothing worth handing out in that case.
    var signingSuggestedBundleID: String? {
        guard let signing = selfCheckResult?["signing"] as? [String: Any] else { return nil }
        let appID = signing["applicationIdentifier"] as? String ?? ""
        guard let dot = appID.firstIndex(of: ".") else { return nil }
        let identifier = String(appID[appID.index(after: dot)...])
        guard !identifier.isEmpty, !identifier.contains("*") else { return nil }
        return identifier
    }
    var signingStatus: String {
        guard let signing = selfCheckResult?["signing"] as? [String: Any] else { return "等待检索" }
        let bundle = signing["bundleIdentifier"] as? String ?? "-"
        let appID = signing["applicationIdentifier"] as? String ?? ""
        if (signing["matchesBundle"] as? NSNumber)?.boolValue == true {
            // 匹配只比对了 App ID 的点后部分：前缀来自描述文件、Team 来自签名，重签工具
            // 混用两者时这里会不一致，但连接与写入都不受影响，所以只作说明不作风险。
            let team = signing["teamIdentifier"] as? String ?? ""
            let note = (signing["prefixDiffersTeam"] as? NSNumber)?.boolValue == true
                ? "（App ID 前缀与证书 Team \(team) 不同，Hotd0g 不依赖该前缀）" : ""
            return "bundle=\(bundle) · appid=\(appID) · 匹配\(note)"
        }
        // A wildcard App ID or a stale entitlement still installs, so the badge
        // alone would look like a coin flip; name the value that makes it connect.
        if appID.isEmpty {
            return "bundle=\(bundle) · 没有 application-identifier · 重签时确认签名工具写入了 application-identifier"
        }
        if signingBundleRepeatsTeam, let suggested = signingSuggestedBundleID {
            return "bundle=\(bundle) · appid=\(appID) · bundle id 带了团队前缀，重签时只填 \(suggested)"
        }
        if let suggested = signingSuggestedBundleID {
            return "bundle=\(bundle) · appid=\(appID) · 不匹配，重签时把 bundle id 改成 \(suggested)"
        }
        return "bundle=\(bundle) · appid=\(appID) · 不匹配，签名工具把通配 App ID 原样写入了，需要按 bundle id 重新生成"
    }
    let requiredCacheColors = 6
    var cacheColorCount: Int { Set(targets.filter(\.editable).compactMap(\.cacheColor)).count }
    var hasRequiredCacheColors: Bool { cacheColorCount >= requiredCacheColors }

    var carPlayReady: Bool {
        guard !selfChecking, selfCheckDate != nil, selfCheckResult?["ok"] as? Bool == true,
              hasAccessBackend, hasRequiredCacheColors else { return false }
        let evidence = selfCheckResult?["evidence"] as? [String: Any]
        let cache = evidence?["mappedCache"] as? [String: Any]
        return cache?["listingSucceeded"] as? Bool == true
    }
    var appGroupStatus: String {
        guard !group.isEmpty else { return "未声明" }
        guard hasAppGroup else { return "已声明，系统未返回容器" }
        return worseQueryAvailable ? "已声明，worse_query 可用" : "已声明，当前系统不使用 worse_query"
    }
    var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        return "\(version)（\(build)）"
    }
    nonisolated static var library: URL {
        WallpaperStorage.library
    }
    private let queue = wallpaperWorkQueue

    init() {
        lastSelfCheckDate = UserDefaults.standard.object(forKey: Self.lastSelfCheckKey) as? Date
        if lastSelfCheckDate != nil { message = "请查找当前的 CarPlay 壁纸缓存。" }
        let width = UserDefaults.standard.integer(forKey: "LMAutoWidth")
        let height = UserDefaults.standard.integer(forKey: "LMAutoHeight")
        if WallpaperStorage.validSize(width: width, height: height) { lastDetectedWallpaperSize = CGSize(width: width, height: height) }
        do {
            try FileManager.default.createDirectory(at: Self.library, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: Self.library, includingPropertiesForKeys: nil)
            history = files.filter { $0.pathExtension == "json" }.compactMap {
                guard let data = try? Data(contentsOf: $0) else { return nil }
                guard let entry = try? JSONDecoder().decode(SavedWallpaper.self, from: data),
                      WallpaperStorage.validSize(width: entry.width, height: entry.height),
                      $0.deletingPathExtension().lastPathComponent == entry.id.uuidString,
                      FileManager.default.fileExists(atPath: entry.bitmap.path) else { return nil }
                return entry
            }.sorted { $0.created > $1.created }
        } catch { message = "无法载入本地历史：\(error.localizedDescription)" }
        backups = (CCEngine.snapshots() as? [[String: Any]] ?? []) + (CCEngine.backups() as? [[String: Any]] ?? [])
    }

    private var cacheMaintenanceQueued = false
    private var lastCacheMaintenance: Date?
    // The home card answers on its own, without waiting for a self-check first.
    // It also must always end at "finished": a row stuck on 检索中 reads like a
    // hang, and that is what an unset date used to cause.
    private var lastHomeCacheCheck: Date?

    func refreshHomeCarPlayStatus() {
        probeAccessChannel()
        guard !homeCacheCheckQueued else { return }
        if let lastHomeCacheCheck, Date().timeIntervalSince(lastHomeCacheCheck) < 30 {
            homeCacheCheckFinished = true
            return
        }
        guard hasAccessBackend else {
            homeCacheSummary = nil
            homeCacheCheckFinished = true
            return
        }
        homeCacheCheckQueued = true
        queue.async {
            let summary = autoreleasepool { () -> CarPlayCacheSummary? in
                var files = CCEngine.availableWallpaperFiles() as? [[String: Any]]
                if files?.isEmpty != false {
                    // No remembered cache to read: locate the container once so the
                    // card can say how many wallpapers exist instead of 未检索到.
                    let found = CCEngine.discover(false) as? [String: Any]
                    files = found?["files"] as? [[String: Any]]
                }
                return files.map { CarPlayCacheSummary(files: $0.map { WallpaperTarget(raw: $0) }) }
            }
            DispatchQueue.main.async {
                self.homeCacheSummary = self.hasAccessBackend ? summary : nil
                self.homeCacheCheckFinished = true
                self.homeCacheCheckQueued = false
                self.lastHomeCacheCheck = Date()
            }
        }
    }

    func maintainCacheSilently() {
        // Share the mutation queue with scan/apply/restore without blocking the UI.
        guard supportsCarPlaySystem, !cacheMaintenanceQueued, !selfChecking else { return }
        if let lastCacheMaintenance, Date().timeIntervalSince(lastCacheMaintenance) < 30 { return }
        cacheMaintenanceQueued = true
        let runID = UUID()
        let connection = CarPlayConnectionEvidence.currentSession()
        queue.async {
            let log = WallpaperRecoveryLog.shared
            log.record(.init(.foreground, .started, runID: runID))
            let result = autoreleasepool {
                CCEngine.maintainWallpaperCache(inBackground: false, cancelled: { false }) as? [String: Any] ?? [:]
            }
            let check = RecoveryCheck(result)
            log.record(.init(.foreground, .checked, runID: runID, check: check))
            DispatchQueue.main.async {
                self.cacheMaintenanceQueued = false
                self.lastCacheMaintenance = Date()
                WallpaperBackgroundRecovery.shared.scheduleIfEligible()
                if check.hasRestoredWallpapers { self.refreshHomeCarPlayStatus() }
                PendingCarPlayRecoveryRestart.record(check: check, runID: runID, connectedAtStart: connection,
                                                    source: .foreground)
            }
        }
    }

    func recordWallpaperOperation(_ code: String, ok: Bool, count: Int? = nil) {
        WallpaperRecoveryLog.shared.record(.init(.manual, .operation, code: code, ok: ok, count: count))
    }

    func report(_ type: String, ok: Bool, _ payload: [String: Any]) {
        Task { await ServiceClient.shared.record(type: type, ok: ok, payload: payload) }
    }

    func prepareOriginal(_ data: Data, source: String, assetID: String?) async -> [SavedWallpaper] {
        guard !busy else { return [] }
        do {
            var incoming = try await Task.detached { try MakerDraft.importPhoto(data: data) }.value
            incoming.remoteSource = source
            incoming.remoteAssetID = assetID
            return await withCheckedContinuation { continuation in
                generatePhotos([incoming], preset: .original, size: .zero) { batches in
                    try? FileManager.default.removeItem(at: incoming.url)
                    continuation.resume(returning: batches.first ?? [])
                }
            }
        } catch {
            message = "无法准备壁纸。"
            return []
        }
    }

    func reportSaved(_ entries: [SavedWallpaper], source: String, assetID: String?) {
        let groups = Dictionary(grouping: entries) { $0.batchID ?? $0.id }
        for group in groups.values {
            guard let entry = group.first else { continue }
            Task { await ServiceClient.shared.submitSaved(entry, source: source, assetID: assetID) }
        }
    }

    func work(_ task: @escaping () -> [String: Any], finish: @escaping ([String: Any]) -> Void) {
        guard !busy else { return }
        busy = true
        queue.async {
            let result = autoreleasepool { task() }
            DispatchQueue.main.async {
                self.busy = false
                finish(result)
                self.backups = (CCEngine.snapshots() as? [[String: Any]] ?? []) + (CCEngine.backups() as? [[String: Any]] ?? [])
            }
        }
    }

    func scan(deep: Bool) {
        guard !busy, !selfChecking else { return }
        guard hasAccessBackend else { message = accessPreparationMessage; return }
        selfCheckResult = nil
        selfCheckDate = nil
        message = deep ? "正在完整扫描容器，请保持应用在前台。首次可能需要数分钟。" : "正在定位壁纸缓存…"
        work({ CCEngine.discover(deep) as? [String: Any] ?? [:] }) { result in
            self.targets = (result["files"] as? [[String: Any]] ?? []).map { WallpaperTarget(raw: $0) }
            if let size = self.detectedWallpaperSize {
                self.lastDetectedWallpaperSize = size
                UserDefaults.standard.set(Int(size.width), forKey: "LMAutoWidth")
                UserDefaults.standard.set(Int(size.height), forKey: "LMAutoHeight")
            }
            self.issues = result["issues"] as? [String] ?? []
            self.root = result["root"] as? String ?? ""
            self.message = result["message"] as? String ?? "扫描失败"
            let editable = self.targets.filter(\.editable).count
            self.lastScanSummary = self.targets.isEmpty
                ? self.message : "记录 \(self.targets.count) 个壁纸位置，可替换 \(editable) 个，缺失 \(self.targets.filter(\.missing).count) 个"
            let ok = result["ok"] as? Bool == true
            if ok { WallpaperBackgroundRecovery.shared.scheduleIfEligible() }
            self.report("scan_result", ok: ok, [
                "message": self.message, "stage": "scan",
                "target_count": self.targets.count, "editable_count": editable,
                "app_group": !self.group.isEmpty
            ])
        }
    }

    func save(image: UIImage, target: WallpaperTarget, completion: @escaping (SavedWallpaper?) -> Void) {
        let entry = SavedWallpaper(id: UUID(), created: Date(), width: target.width, height: target.height, mode: target.mode)
        work({
            let encoded = CCEngine.encode(image, to: entry.bitmap.path) as? [String: Any] ?? [:]
            guard encoded["ok"] as? Bool == true else { return encoded }
            do {
                guard let jpeg = image.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
                try jpeg.write(to: entry.preview, options: .atomic)
                try JSONEncoder().encode(entry).write(to: Self.library.appendingPathComponent("\(entry.id).json"), options: .atomic)
                return ["ok": true]
            } catch { return ["ok": false, "message": error.localizedDescription] }
        }) { result in
            if result["ok"] as? Bool == true {
                self.history.insert(entry, at: 0)
                self.message = "壁纸已生成并保存。确认后可替换目标缓存。"
                completion(entry)
                self.reportSaved([entry], source: "photo", assetID: nil)
            } else { self.message = result["message"] as? String ?? "生成失败"; completion(nil) }
        }
    }

    func importSharedCode(_ code: String, manifest: ServiceClient.WallpaperCodeManifest, completion: @escaping (String) -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                guard manifest.entries.count == 1 else { throw URLError(.cannotDecodeContentData) }
                var payloads: [Data] = []
                for (index, item) in manifest.entries.enumerated() {
                    let data = try await ServiceClient.shared.wallpaperCodeFile(code, index: index)
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard data.count == item.bytes, digest == item.sha256 else { throw URLError(.cannotDecodeContentData) }
                    payloads.append(data)
                }
                busy = false
                work({
                    var entries: [SavedWallpaper] = []
                    var paths: [URL] = []
                    let batch = UUID()
                    do {
                        for (index, data) in payloads.enumerated() {
                            guard let image = CCEngine.decodeBitmap(data), let cg = image.cgImage,
                                  WallpaperStorage.validSize(width: cg.width, height: cg.height),
                                  let jpg = image.jpegData(compressionQuality: 0.85), let png = image.pngData() else { throw URLError(.cannotDecodeContentData) }
                            let entry = SavedWallpaper(id: UUID(), created: Date(), width: cg.width, height: cg.height,
                                mode: "导入", batchID: batch, customName: manifest.title, preservePixels: true,
                                sharedAuthor: manifest.author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? manifest.author : "车友")
                            let metadata = Self.library.appendingPathComponent("\(entry.id).json")
                            paths += [entry.bitmap, entry.preview, entry.originalImage, metadata]
                            try data.write(to: entry.bitmap, options: .atomic)
                            try jpg.write(to: entry.preview, options: .atomic)
                            try png.write(to: entry.originalImage, options: .atomic)
                            try JSONEncoder().encode(entry).write(to: metadata, options: .atomic)
                            entries.append(entry)
                        }
                        return ["entries": entries]
                    } catch {
                        for path in paths { try? FileManager.default.removeItem(at: path) }
                        return ["error": error.localizedDescription]
                    }
                }) { result in
                    let entries = result["entries"] as? [SavedWallpaper] ?? []
                    self.history.insert(contentsOf: entries, at: 0)
                    completion(entries.isEmpty ? "导入失败，请重试。" : "已保存到我的壁纸。")
                }
            } catch {
                busy = false
                completion("下载或校验失败，请检查分享码和网络。")
            }
        }
    }

    func importBitmaps(_ urls: [URL], completion: @escaping (String) -> Void) {
        guard !busy, !urls.isEmpty else { return }
        work({
            var entries: [SavedWallpaper] = []
            var errors: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard url.pathExtension.lowercased() == "cpbitmap" else { errors.append("\(url.lastPathComponent)：文件类型不正确"); continue }
                do {
                    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 100_000_000 else {
                        errors.append("\(url.lastPathComponent)：文件无效或超过 100 MB"); continue
                    }
                    let data = try Data(contentsOf: url)
                    guard data.count == size, let image = CCEngine.decodeBitmap(data), let cg = image.cgImage,
                          WallpaperStorage.validSize(width: cg.width, height: cg.height),
                          let jpg = image.jpegData(compressionQuality: 0.85), let png = image.pngData() else {
                        errors.append("\(url.lastPathComponent)：无法解码"); continue
                    }
                    let entry = SavedWallpaper(id: UUID(), created: Date(), width: cg.width, height: cg.height,
                        mode: "导入", customName: url.deletingPathExtension().lastPathComponent, preservePixels: true)
                    let metadata = Self.library.appendingPathComponent("\(entry.id).json")
                    do {
                        try data.write(to: entry.bitmap, options: .atomic)
                        try jpg.write(to: entry.preview, options: .atomic)
                        try png.write(to: entry.originalImage, options: .atomic)
                        try JSONEncoder().encode(entry).write(to: metadata, options: .atomic)
                        entries.append(entry)
                    } catch {
                        for file in [entry.bitmap, entry.preview, entry.originalImage, metadata] { try? FileManager.default.removeItem(at: file) }
                        throw error
                    }
                } catch { errors.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            return ["entries": entries, "errors": errors]
        }) { result in
            let entries = result["entries"] as? [SavedWallpaper] ?? []
            let errors = result["errors"] as? [String] ?? []
            self.history.insert(contentsOf: entries.reversed(), at: 0)
            completion("已导入 \(entries.count) 个文件。" + (errors.isEmpty ? "" : "\n" + errors.joined(separator: "\n")))
        }
    }

    func unlockWallpapers() {
        guard !busy else { return }
        message = "正在解除壁纸锁定…"
        work({ CCEngine.unlockWallpapers() as? [String: Any] ?? [:] }) { result in
            self.message = result["message"] as? String ?? "解锁失败"
            self.lastUnlockSummary = self.message
            self.recordWallpaperOperation("unlock", ok: result["ok"] as? Bool == true, count: result["unlocked"] as? Int)
        }
    }

    func repairMissing(_ requested: [WallpaperTarget]) {
        guard !busy else { return }
        let pending = requested.filter(\.repairable)
        guard !pending.isEmpty else { return }
        message = "正在按原位置补回壁纸…"
        work({
            var repaired = 0
            var details: [String] = []
            for target in pending {
                let result = CCEngine.repairCache(target.raw) as? [String: Any] ?? [:]
                if result["ok"] as? Bool == true { repaired += 1 }
                details.append("\(target.name)：\(result["message"] as? String ?? "未能完成")")
            }
            return ["message": "已补回并核对 \(repaired)/\(pending.count) 个文件。\n" + details.joined(separator: "\n"), "repaired": repaired]
        }) { result in
            self.lastRepairSummary = result["message"] as? String ?? "未能完成补回。"
            let repaired = result["repaired"] as? Int ?? 0
            self.recordWallpaperOperation("repair", ok: repaired == pending.count, count: repaired)
            self.scan(deep: true)
        }
    }

    func apply(entry: SavedWallpaper, target: WallpaperTarget) {
        guard !busy, !selfChecking else { return }
        guard hasAccessBackend else { message = accessPreparationMessage; return }
        guard target.editable, targets.contains(where: { $0.id == target.id && $0.editable }) else {
            message = "所选缓存已失效，请重新查找后再应用。"
            return
        }
        message = "正在备份、写入并校验…"
        work({
            let backup = CCEngine.saveSnapshot([target.raw]) as? [String: Any] ?? [:]
            guard backup["ok"] as? Bool == true else { return backup }
            return CCEngine.apply(target.raw, source: entry.bitmap.path) as? [String: Any] ?? [:]
        }) { result in
            self.message = result["message"] as? String ?? "写入失败"
            self.lastApplySummary = self.message
            // Snapshots are invalid after a mutation attempt; require a rescan.
            self.targets = []
            let ok = result["ok"] as? Bool == true
            self.recordWallpaperOperation("apply", ok: ok, count: ok ? 1 : 0)
            if ok { WallpaperBackgroundRecovery.shared.scheduleIfEligible() }
            self.report("apply_result", ok: ok, [
                "message": self.message, "stage": "apply", "completed": ok ? 1 : 0, "total": 1,
                "target_width": target.width, "target_height": target.height, "mode": target.mode,
                "output_width": entry.width, "output_height": entry.height,
                "app_group": !self.group.isEmpty
            ])
        }
    }

    func clearWallpaperImages() {
        guard !busy else { return }
        guard hasAccessBackend else { message = accessPreparationMessage; return }
        message = "正在清空壁纸缓存…"
        PendingCarPlayRecoveryRestart.clear()
        work({ CCEngine.clearWallpaperImages() as? [String: Any] ?? [:] }) { result in
            self.message = result["message"] as? String ?? "清空壁纸缓存失败"
            self.targets = []
            self.recordWallpaperOperation("clear", ok: result["ok"] as? Bool == true, count: result["removed"] as? Int)
        }
    }

    func restore(_ backup: [String: Any]) {
        guard !busy, let path = backup["path"] as? String else { return }
        guard hasAccessBackend else { message = accessPreparationMessage; return }
        message = "正在恢复并校验…"
        PendingCarPlayRecoveryRestart.clear()
        work({ CCEngine.restore(path) as? [String: Any] ?? [:] }) { result in
            self.message = result["message"] as? String ?? "恢复失败"
            self.targets = []
            self.recordWallpaperOperation("restore", ok: result["ok"] as? Bool == true)
            self.report("restore_result", ok: result["ok"] as? Bool == true, [
                "message": self.message, "stage": "restore", "app_group": !self.group.isEmpty
            ])
        }
    }

    func generateDiagnosticReport() {
        guard !busy else { return }
        busy = true
        diagnosticReport = .generating
        Task {
            defer { busy = false }
            let network = await NetworkCheck.collect()
            let recovery: Result<[WallpaperRecoveryEvent], Error>
            do {
                recovery = .success(try await WallpaperRecoveryLog.shared.snapshot())
            } catch {
                recovery = .failure(error)
            }
            do {
                let url = try await writeDiagnosticReport(network: network, recovery: recovery)
                diagnosticReport = .ready(url)
            } catch {
                diagnosticReport = .failed
            }
        }
    }

    private func writeDiagnosticReport(network: [String: Any],
                                       recovery: Result<[WallpaperRecoveryEvent], Error>) async throws -> URL {
        let version = appVersion
        let iOSVersion = UIDevice.current.systemVersion
        let snapshot: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: Date()),
            "system": iOSVersion, "model": UIDevice.current.model,
            "appGroup": group, "root": root, "message": message, "issues": issues,
            "targets": targets.map(\.raw), "selfCheck": selfCheckResult ?? [:],
            "appVersion": version, "appGroupStatus": appGroupStatus,
            "accessChannel": accessChannelStatus,
            "lastScan": lastScanSummary ?? "本次启动尚未查找",
            "lastApply": lastApplySummary ?? "本次启动尚未应用",
            "lastUnlock": lastUnlockSummary ?? "本次启动尚未解锁",
            "network": network
        ]
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    var report = snapshot
                    report["log"] = CCEngine.logs()
                    report["wallpaperFileHistory"] = CCEngine.wallpaperDiagnosticHistory()
                    switch recovery {
                    case .success(let events):
                        let encoder = JSONEncoder()
                        encoder.dateEncodingStrategy = .iso8601
                        let history = WallpaperRecoveryExport(events: events, appVersion: version, iOSVersion: iOSVersion)
                        report["wallpaperRecovery"] = try JSONSerialization.jsonObject(with: encoder.encode(history))
                    case .failure(let error):
                        let failure = error as NSError
                        report["wallpaperRecovery"] = ["status": "unavailable", "errorDomain": failure.domain,
                                                       "errorCode": failure.code]
                    }
                    let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("CarVista-Diagnostic-Report.json")
                    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    return url
                })
            }
        }
    }

    func saveVariants(image: UIImage, modes: [String], preservePixels: Bool = false, completion: @escaping ([SavedWallpaper]) -> Void) {
        guard !busy else { return }
        guard let cg = image.cgImage, WallpaperStorage.validSize(width: cg.width, height: cg.height),
              !modes.isEmpty, Set(modes).count == modes.count,
              modes.allSatisfy({ ["深色", "浅色"].contains($0) }) else {
            message = "图片尺寸或外观选项无效"; completion([]); return
        }
        let batch = UUID()
        let entries = modes.map { SavedWallpaper(id: UUID(), created: Date(), width: cg.width,
            height: cg.height, mode: $0, batchID: batch, preservePixels: preservePixels) }
        message = "正在保存壁纸…"
        work({
            var failure: String?
            do {
                // Only the history thumbnail is reduced. The CPBitmap and PNG
                // retain every original pixel, including for very wide screens.
                let ratio = min(1, 512 / max(image.size.width, image.size.height))
                let previewSize = CGSize(width: max(1, image.size.width * ratio), height: max(1, image.size.height * ratio))
                let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.preferredRange = .standard
                let preview = UIGraphicsImageRenderer(size: previewSize, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: previewSize))
                }
                guard let jpeg = preview.jpegData(compressionQuality: 0.85), let png = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
                for entry in entries {
                    let encoded = CCEngine.encode(image, to: entry.bitmap.path) as? [String: Any] ?? [:]
                    guard encoded["ok"] as? Bool == true else {
                        failure = encoded["message"] as? String ?? "当前系统无法生成壁纸文件"; break
                    }
                    try jpeg.write(to: entry.preview, options: .atomic)
                    try png.write(to: entry.originalImage, options: .atomic)
                    try JSONEncoder().encode(entry).write(to: Self.library.appendingPathComponent("\(entry.id).json"), options: .atomic)
                }
            } catch { failure = error.localizedDescription }
            if let failure {
                for entry in entries {
                    for url in [entry.bitmap, entry.preview, entry.originalImage, Self.library.appendingPathComponent("\(entry.id).json")] {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                return ["ok": false, "message": failure]
            }
            return ["ok": true]
        }) { result in
            if result["ok"] as? Bool == true {
                self.history.insert(contentsOf: entries, at: 0)
                self.message = "已保存到历史记录，可随时应用或分享。"
                completion(entries)
                self.reportSaved(entries, source: "photo", assetID: nil)
            } else {
                self.message = result["message"] as? String ?? "保存失败"
                completion([])
            }
        }
    }

    func applyBatch(entries: [SavedWallpaper], targets: [WallpaperTarget], completion: @escaping (Int) -> Void) {
        guard !busy else { return }
        guard !targets.isEmpty, targets.allSatisfy({ $0.editable || $0.creatable }),
              Set(targets.map(\.id)).count == targets.count, !entries.isEmpty else {
            message = "所选缓存不可替换，请重新查找。"; completion(0); return
        }
        guard targets.allSatisfy({ target in entries.count == 1 || entries.contains(where: { $0.mode == target.mode }) }) else {
            message = "没有对应外观的壁纸，请重新选择。"; completion(0); return
        }
        message = "正在备份并应用壁纸…"
        let replaceBatch: () -> [String: Any] = {
            let existing = targets.filter(\.editable)
            if !existing.isEmpty {
                let backup = CCEngine.saveSnapshot(existing.map(\.raw)) as? [String: Any] ?? [:]
                guard backup["ok"] as? Bool == true else { return ["completed": 0, "message": backup["message"] as? String ?? "备份失败"] }
            }
            var completed = 0
            var notes: [String] = []
            for target in targets {
                guard let entry = entries.first(where: { $0.mode == target.mode }) ?? (entries.count == 1 ? entries.first : nil) else {
                    return ["completed": completed, "message": "已应用 \(completed)/\(targets.count) 个。没有对应外观的壁纸，请重新选择。"]
                }
                // Write the saved CPBitmap bytes directly; never resize to the old cache.
                let source = entry.bitmap.path
                let result = CCEngine.apply(target.raw, source: source) as? [String: Any] ?? [:]
                if result["ok"] as? Bool != true {
                    let failure = result["message"] as? String ?? "写入失败"
                    let recovery = completed > 0 ? "。已完成的项目可在备份与恢复中还原。" : ""
                    return ["completed": completed, "message": "已应用 \(completed)/\(targets.count) 个。\(failure)\(recovery)"]
                }
                completed += 1
                if let note = result["message"] as? String { notes.append("\(target.mode)：\(note)") }
            }
            // Verify the entire selection again after the last write, so an earlier
            // variant disappearing during a batch cannot be reported as full success.
            var verified = 0
            for target in targets {
                let entry = entries.first(where: { $0.mode == target.mode }) ?? entries[0]
                let check = CCEngine.verify(target.raw, source: entry.bitmap.path) as? [String: Any] ?? [:]
                if check["ok"] as? Bool == true { verified += 1 }
                else { notes.append("\(target.mode)：写后复核未通过，请重新查找。") }
            }
            return ["completed": verified, "message": "\(verified)/\(targets.count) 个壁纸文件已通过写后核对。\n" + notes.joined(separator: "\n")]
        }
        work({
            var result = replaceBatch()
            // Re-read target versions before the selection list becomes interactive again.
            let refreshed = CCEngine.discover(false) as? [String: Any] ?? [:]
            result["refreshedTargets"] = refreshed["files"] as? [[String: Any]] ?? []
            return result
        }) { result in
            self.message = result["message"] as? String ?? "应用失败"
            self.lastApplySummary = self.message
            self.targets = (result["refreshedTargets"] as? [[String: Any]] ?? []).map { WallpaperTarget(raw: $0) }
            let completed = result["completed"] as? Int ?? 0
            self.recordWallpaperOperation("apply", ok: completed == targets.count, count: completed)
            if completed > 0 { WallpaperBackgroundRecovery.shared.scheduleIfEligible() }
            self.report("apply_result", ok: completed == targets.count && !targets.isEmpty, [
                "message": self.message, "stage": "apply", "completed": completed, "total": targets.count,
                "target_width": targets.first?.width ?? 0, "target_height": targets.first?.height ?? 0,
                "mode": targets.first?.mode ?? "",
                "output_width": entries.first?.width ?? 0, "output_height": entries.first?.height ?? 0,
                "app_group": !self.group.isEmpty
            ])
            completion(completed)
        }
    }

    func deleteHistory(_ entries: [SavedWallpaper]) {
        guard !busy else { return }
        var removed = Set<UUID>()
        var failures = 0
        for entry in entries {
            do {
                // Delete the index last: interrupted removal can be retried.
                for url in [entry.bitmap, entry.preview, entry.originalImage, Self.library.appendingPathComponent("\(entry.id).json")] {
                    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                }
                removed.insert(entry.id)
            } catch { failures += 1 }
        }
        history.removeAll { removed.contains($0.id) }
        message = failures == 0 ? "已删除本地记录，已应用的壁纸和恢复备份未改变。" : "部分记录未能删除，请重试。"
    }

    func renameHistory(_ entries: [SavedWallpaper], name: String) {
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !busy, !title.isEmpty else { return }
        for entry in entries {
            guard let index = history.firstIndex(where: { $0.id == entry.id }) else { continue }
            var updated = history[index]; updated.customName = title
            do {
                try JSONEncoder().encode(updated).write(to: Self.library.appendingPathComponent("\(entry.id).json"), options: .atomic)
                history[index] = updated
            } catch { message = "重命名失败：\(error.localizedDescription)" }
        }
    }
}

struct WorkshopView: View {
    @EnvironmentObject var model: WorkshopModel
    @State private var deepScan = false
    var body: some View {
        TabView {
            CompatibleNavigation {
                List {
                    Section {
                        Label("CarVista", systemImage: "car.side.fill").font(.title2.bold())
                        Text("自定义你的车机壁纸").foregroundStyle(.secondary)
                        Text("App 支持 \(CarPlayCompatibility.appSupportSummary)").font(.caption)
                        Text(CarPlayCompatibility.wallpaperSupportRequirement).font(.caption).foregroundStyle(.secondary)
                    }
                    Section("缓存与连接") {
                        Text(model.message).textSelection(.enabled)
                        if model.busy {
                            ProgressView()
                            Button("停止完整扫描") { CCEngine.cancelScan() }
                        }
                        Button("查找 / 刷新车机壁纸") { model.scan(deep: false) }.disabled(model.busy || !model.hasAccessBackend)
                        Button("首次完整扫描") { deepScan = true }.disabled(model.busy || !model.hasAccessBackend)
                        if !model.hasAccessBackend { Text(model.accessPreparationMessage).foregroundStyle(.red) }
                    }
                    Section("选择要替换的壁纸") {
                        if model.targets.isEmpty { Text("扫描后显示实际缓存文件。深色与浅色需要分别选择和应用。").foregroundStyle(.secondary) }
                        ForEach(model.targets) { target in
                            NavigationLink {
                                EditorView(target: target)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(target.name).font(.headline)
                                    Text("\(target.mode) · \(target.width) × \(target.height)").font(.caption)
                                    if !target.editable { Text("格式或尺寸无法确认，禁止替换").foregroundStyle(.red).font(.caption) }
                                }
                            }.disabled(!target.editable || model.busy)
                        }
                    }
                    if !model.issues.isEmpty {
                        Section("扫描详情") { ForEach(Array(model.issues.prefix(30).enumerated()), id: \.offset) { _, item in Text(item).font(.caption) } }
                    }
                }
                .navigationTitle("壁纸")
                .confirmationDialog("完整扫描可能需要数分钟，请保持应用在前台。", isPresented: $deepScan, titleVisibility: .visible) {
                    Button("开始完整扫描") { model.scan(deep: true) }
                }
            }.tabItem { Label("壁纸", systemImage: "photo") }
            CompatibleNavigation { HistoryView() }.tabItem { Label("历史", systemImage: "clock") }
            CompatibleNavigation { BackupsView() }.tabItem { Label("恢复", systemImage: "arrow.uturn.backward") }
            CompatibleNavigation { HelpView() }.tabItem { Label("说明", systemImage: "info.circle") }
        }.tint(.teal)
    }
}

struct EditorView: View {
    @EnvironmentObject var model: WorkshopModel
    let target: WallpaperTarget
    @State private var selection: CompatiblePhoto?
    @State private var source: UIImage?
    @State private var zoom = 1.0
    @State private var x = 0.5
    @State private var y = 0.5
    @State private var saved: SavedWallpaper?
    @State private var confirm = false
    @State private var loading = false
    @State private var error: String?
    private var rendered: UIImage? {
        guard let source, target.editable else { return nil }
        let targetSize = CGSize(width: target.width, height: target.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true; format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            UIColor.black.setFill(); UIRectFill(CGRect(origin: .zero, size: targetSize))
            source.draw(in: CropGeometry.rect(source: source.size, target: targetSize, zoom: zoom, x: x, y: y))
        }
    }
    var body: some View {
        Form {
            Section("目标") { Text(target.name); Text("\(target.mode) · \(target.width) × \(target.height)") }
            Section("选图与裁剪") {
                CompatiblePhotoPicker(selection: $selection) { Label("从相册选择图片", systemImage: "photo.on.rectangle") }
                    .disabled(model.busy || loading)
                if loading { ProgressView("载入图片…") }
                if let source {
                    GeometryReader { proxy in
                        let size = CGSize(width: proxy.size.width, height: proxy.size.height)
                        let rect = CropGeometry.rect(source: source.size, target: size, zoom: zoom, x: x, y: y)
                        Image(uiImage: source).resizable().frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                    .aspectRatio(CGFloat(target.width) / CGFloat(target.height), contentMode: .fit)
                    .clipped().background(.black)
                    Text("缩放"); Slider(value: $zoom, in: 1...4)
                    Text("左右位置"); Slider(value: $x, in: 0...1)
                    Text("上下位置"); Slider(value: $y, in: 0...1)
                }
                Button("生成并保存壁纸") {
                    guard let image = rendered else { return }
                    model.save(image: image, target: target) { saved = $0 }
                }.disabled(source == nil || model.busy)
                if let saved { CompatibleShareButton("导出 CPBitmap", item: saved.bitmap) }
            }.disabled(model.busy)
            Section("应用") {
                Text("只替换上面选中的一个文件。写入前自动备份，完成后校验；另一种外观需单独操作。")
                Button("备份并替换这个壁纸") { confirm = true }.disabled(saved == nil || model.busy)
                Text(model.message).textSelection(.enabled)
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("编辑\(target.mode)壁纸")
        .onCompatibleChange(of: zoom) { _, _ in saved = nil }
        .onCompatibleChange(of: x) { _, _ in saved = nil }
        .onCompatibleChange(of: y) { _, _ in saved = nil }
        .task(id: selection) {
            guard let selection else { return }
            loading = true; saved = nil; error = nil
            do {
                guard let data = try await selection.loadData(),
                      let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
                source = UIImage(cgImage: cg); zoom = 1; x = 0.5; y = 0.5
            } catch { source = nil; self.error = error.localizedDescription }
            loading = false
        }
        .confirmationDialog("替换 \(target.name)？原文件将自动备份。", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认备份并替换") { if let saved { model.apply(entry: saved, target: target) } }
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject var model: WorkshopModel
    @State private var pending: SavedWallpaper?
    var body: some View {
        List {
            Text(model.message)
            if model.history.isEmpty { Text("生成的壁纸会保存在这里，重开应用后仍可使用。") }
            ForEach(model.history) { entry in
                VStack(alignment: .leading, spacing: 10) {
                    if let image = UIImage(contentsOfFile: entry.preview.path) { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 140) }
                    Text("\(entry.mode) · \(entry.width) × \(entry.height)")
                    Text(entry.created, style: .date).font(.caption)
                    CompatibleShareButton("导出 CPBitmap", item: entry.bitmap)
                    if model.supportsCarPlaySystem {
                        Button("选择目标并应用") { pending = entry }.disabled(model.busy)
                    }
                }
            }
        }.navigationTitle("壁纸历史")
        .sheet(item: $pending) { entry in
            CompatibleNavigation {
                List {
                    Text("请选择相同尺寸的缓存文件。点击后自动备份并替换。")
                    ForEach(model.targets.filter { $0.width == entry.width && $0.height == entry.height }) { target in
                        Button(target.name) { model.apply(entry: entry, target: target); pending = nil }.disabled(model.busy)
                    }
                    if model.targets.isEmpty { Text("请先回到壁纸页扫描缓存。") }
                }.navigationTitle("应用到哪个壁纸")
                    .toolbar { Button("取消") { pending = nil } }
            }
        }
    }
}

struct BackupsView: View {
    @EnvironmentObject var model: WorkshopModel
    @State private var chosen: [String: Any]?
    @State private var confirming = false
    @State private var clearing = false
    var body: some View {
        List {
            Section {
                Button("清空壁纸缓存", role: .destructive) { clearing = true }
                    .disabled(model.busy || !model.hasAccessBackend)
            } footer: {
                Text(model.supportsCarPlaySystem ? "清空后，请到车机依次设定 6 张壁纸，让系统重新生成缓存。" : model.accessPreparationMessage)
            }
            if model.busy { ProgressView(model.message) } else { Text(model.message).font(.footnote) }
            Section("应用前备份") {
                Text("保留最近 10 次应用备份。卸载 App 会删除本机备份。").font(.footnote).foregroundStyle(.secondary)
                ForEach(Array(model.backups.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item["name"] as? String ?? "备份")
                        if let date = item["date"] as? Date { Text(date, format: .dateTime.year().month().day().hour().minute()).font(.caption).foregroundStyle(.secondary) }
                        Button("恢复此备份") { chosen = item; confirming = true }
                            .disabled(model.busy || !model.hasAccessBackend)
                    }
                }
            }
        }.navigationTitle("备份与恢复")
        .interactiveDismissDisabled(model.busy)
        .confirmationDialog("恢复这次应用前的壁纸？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认恢复") { if let chosen { model.restore(chosen) } }
        }
        .confirmationDialog("清空车机壁纸缓存？已缓存的壁纸图片会被删除。", isPresented: $clearing, titleVisibility: .visible) {
            Button("确认清空", role: .destructive) { model.clearWallpaperImages() }
        }
    }
}

struct HelpView: View {
    @EnvironmentObject var model: WorkshopModel
    @AppStorage("CarWallpaperBoundCar") private var diagnosticsCarID = ""
    @State private var showingDiagnosticsBinding = false
    @State private var unlockConfirm = false
    var body: some View {
        List {
            Section {
                if let car = UUID(uuidString: diagnosticsCarID) {
                    NavigationLink(destination: CarWallpaperDiagnosticsView(car: car)) {
                        Label("车机诊断日志", systemImage: "doc.text")
                    }
                } else {
                    Button { showingDiagnosticsBinding = true } label: {
                        Label("车机诊断日志", systemImage: "doc.text")
                    }
                }
            } footer: {
                if UUID(uuidString: diagnosticsCarID) == nil {
                    Text("绑定车机后即可查看和导出上传的日志。")
                }
            }
            Section {
                CompatibleValueRow("系统", value: "iOS \(UIDevice.current.systemVersion)")
                CompatibleValueRow("CarVista", value: model.appVersion)
                diagnosticRow("签名容器", result: model.appGroupStatus)
                diagnosticRow("App Group", result: model.group.isEmpty ? "未提供" : model.group)
                diagnosticRow("最近查找", result: model.lastScanSummary ?? "本次启动尚未查找")
                diagnosticRow("最近应用", result: model.lastApplySummary ?? "本次启动尚未应用")
                diagnosticRow("最近解锁", result: model.lastUnlockSummary ?? "本次启动尚未解锁")
                Button("解锁壁纸") { unlockConfirm = true }
                    .disabled(model.busy || !model.hasAccessBackend)
            } header: {
                Text("诊断摘要")
            } footer: {
                Text("遇到应用失败时，可直接截取这一区域。解锁只去掉车机壁纸文件上的锁定，不改图片。查找、应用和解锁结果会保留到本次启动结束。")
            }
            Section("诊断报告") {
                Button {
                    model.generateDiagnosticReport()
                } label: {
                    if case .generating = model.diagnosticReport {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在生成诊断报告…")
                        }
                    } else {
                        Label("生成诊断报告", systemImage: "doc.text")
                    }
                }
                .disabled(model.busy)

                if case .ready(let url) = model.diagnosticReport {
                    CompatibleShareButton(item: url) { Label("导出报告", systemImage: "square.and.arrow.up") }
                } else {
                    Button {} label: { Label("导出报告", systemImage: "square.and.arrow.up") }
                        .disabled(true)
                }

                if case .failed = model.diagnosticReport {
                    Text("报告生成失败，请重试。")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            Section("开源") {
                Link("WQFiles / kolbicz", destination: URL(string: "https://github.com/kolbicz/WQFiles")!)
                Link("worse_query / forcequitOS", destination: URL(string: "https://github.com/forcequitOS/worse_query")!)
                Text("GPL-3.0-or-later。访问模块版权属于原作者。")
                if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil) { CompatibleShareButton("查看 / 导出 GPL 许可证", item: license) }
            }
        }
        .navigationTitle("检查与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingDiagnosticsBinding) { CarWallpaperBindingSheet() }
        .confirmationDialog("解除车机壁纸锁定？解除后，其他软件或系统可能再次替换这些壁纸。", isPresented: $unlockConfirm, titleVisibility: .visible) {
            Button("解锁壁纸", role: .destructive) { model.unlockWallpapers() }
            Button("取消", role: .cancel) {}
        }
    }

    private func diagnosticRow(_ title: String, result: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(result).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum NetworkCheck {
    private struct PathFacts: Sendable {
        var status: String
        var interface: String
        var expensive: Bool
        var constrained: Bool
    }

    private struct LinkProbe {
        var url: String
        var finalURL = ""
        var host = ""
        var status: Int
        var milliseconds: Int
        var bytes: Int
        var contentType = ""
        var data = Data()
        var error: String
        var nserror: [String: Any] = [:]
        var redirects: [String] = []
        var metrics: [String: Any] = [:]
        var trust: [[String: Any]] = []
        var session = ""

        var dictionary: [String: Any] {
            var item: [String: Any] = [
                "url": url,
                "finalURL": finalURL.isEmpty ? url : finalURL,
                "host": host,
                "ok": (200..<400).contains(status),
                "status": status,
                "milliseconds": milliseconds,
                "bytes": bytes,
                "error": error,
                "session": session
            ]
            if !nserror.isEmpty { item["nserror"] = nserror }
            if !redirects.isEmpty { item["redirects"] = redirects }
            if !metrics.isEmpty { item["metrics"] = metrics }
            if !trust.isEmpty { item["trust"] = trust }
            return item
        }
    }

    static func collect() async -> [String: Any] {
        let transport = DiagnosticTransport()
        defer { transport.finish() }
        async let path = pathFacts()
        let baiduURL = URL(string: "https://www.baidu.com")!
        let backendURL = ServiceGate.baseURL
        async let baiduBusiness = transport.business(baiduURL)
        async let baiduDefault = transport.systemDefault(baiduURL)
        async let backendBusiness = transport.business(backendURL)
        async let backendDefault = transport.systemDefault(backendURL)
        let facts = await path
        let baidu = pair(business: await baiduBusiness, systemDefault: await baiduDefault)
        let backend = pair(business: await backendBusiness, systemDefault: await backendDefault)
        let image = await probeGalleryImage(transport)
        var text = summaryText(facts: facts, baidu: baidu.business, backend: backend.business, image: image)
        if baidu.dictionary["comparison"] as? String == "业务会话与系统默认会话结果不同" { text += "百度两次检查结果不同。" }
        if backend.dictionary["comparison"] as? String == "业务会话与系统默认会话结果不同" { text += "网站两次检查结果不同。" }
        if let address = remoteAddress(backend.systemDefault.metrics) { text += "网站远端地址 \(address)。" }
        if let address = remoteAddress(image.metrics) { text += "图片远端地址 \(address)。" }
        return [
            "summary": text,
            "certificateTrust": "图库等业务请求使用 URLSession.shared，没有自定义证书信任回调。诊断用的系统默认会话只调用 SecTrustEvaluateWithError 记录结果，然后 performDefaultHandling，不接受也不拒绝证书。",
            "metricsSource": "连接时间、TLS 握手时间、网络协议和 remoteAddress 来自系统默认 URLSession 的 URLSessionTaskMetrics。业务请求走 URLSession.shared，系统不向它提供这些指标。",
            "customTrustDelegate": false,
            "status": facts.status,
            "interface": facts.interface,
            "expensive": facts.expensive,
            "constrained": facts.constrained,
            "baidu": baidu.dictionary,
            "backend": backend.dictionary,
            "image": image.dictionary
        ]
    }

    private struct ProbePair {
        var business: LinkProbe
        var systemDefault: LinkProbe
        var dictionary: [String: Any] {
            let same = business.dictionary["ok"] as? Bool == systemDefault.dictionary["ok"] as? Bool
            return [
                "comparison": same ? "业务会话与系统默认会话结果一致" : "业务会话与系统默认会话结果不同",
                "business": business.dictionary,
                "systemDefault": systemDefault.dictionary
            ]
        }
    }

    private static func pair(business: LinkProbe, systemDefault: LinkProbe) -> ProbePair {
        ProbePair(business: business, systemDefault: systemDefault)
    }

    private static func remoteAddress(_ metrics: [String: Any]) -> String? {
        let rows = metrics["transactions"] as? [[String: Any]] ?? []
        return rows.compactMap { $0["remoteAddress"] as? String }.first { !$0.isEmpty }
    }

    private static func errorCode(_ value: Any?) -> Int {
        (value as? [String: Any])?["code"] as? Int ?? 0
    }

    private static func summaryText(facts: PathFacts, baidu: LinkProbe, backend: LinkProbe, image: ImageProbe) -> String {
        var notes = ["\(facts.interface) \(facts.status)"]
        if facts.expensive { notes.append("计费网络") }
        if facts.constrained { notes.append("低数据模式") }
        return "\(notes.joined(separator: "，"))。\(detail("百度", baidu))。\(detail("网站", backend))。\(image.sentence)。"
    }

    private static func detail(_ name: String, _ probe: LinkProbe) -> String {
        if (200..<400).contains(probe.status) {
            return "\(name)可访问（\(probe.status)，\(probe.milliseconds)毫秒）"
        }
        if probe.status > 0 {
            return "\(name)已连通但返回 \(probe.status)（\(probe.milliseconds)毫秒）"
        }
        let code = errorCode(probe.nserror)
        if code == -1200 { return "\(name) TLS 失败（NSURLErrorDomain -1200）" }
        let reason = probe.error.isEmpty ? "无法连接" : probe.error
        return "\(name)无法连接（\(reason)）"
    }

    private struct ImageProbe {
        var url = ""
        var resolved = ""
        var host = ""
        var finalURL = ""
        var status = 0
        var milliseconds = 0
        var bytes = 0
        var contentType = ""
        var error: String
        var nserror: [String: Any] = [:]
        var redirects: [String] = []
        var metrics: [String: Any] = [:]
        var trust: [[String: Any]] = []
        var business: [String: Any] = [:]
        var systemDefault: [String: Any] = [:]

        var ok: Bool { (200..<300).contains(status) && error.isEmpty }

        var dictionary: [String: Any] {
            var item: [String: Any] = [
                "url": url, "resolved": resolved, "host": host,
                "finalURL": finalURL.isEmpty ? resolved : finalURL,
                "ok": ok, "status": status, "milliseconds": milliseconds,
                "bytes": bytes, "contentType": contentType, "error": error
            ]
            if !nserror.isEmpty { item["nserror"] = nserror }
            if !redirects.isEmpty { item["redirects"] = redirects }
            if !metrics.isEmpty { item["metrics"] = metrics }
            if !trust.isEmpty { item["trust"] = trust }
            if !business.isEmpty { item["business"] = business }
            if !systemDefault.isEmpty { item["systemDefault"] = systemDefault }
            return item
        }

        var sentence: String {
            let base: String
            if ok {
                base = "图库预览图可打开（\(status)，\(milliseconds)毫秒，\(bytes)字节）"
            } else {
                let code = (nserror["code"] as? Int) == -1200 ? "TLS -1200" : ""
                let reason = error.isEmpty ? "无法下载" : error
                let address = finalURL.isEmpty ? (resolved.isEmpty ? url : resolved) : finalURL
                let prefix = code.isEmpty ? reason : "\(reason)，\(code)"
                base = address.isEmpty ? "图库预览图打不开（\(prefix)）" : "图库预览图打不开（\(prefix)）。地址 \(address)"
            }
            let businessOK = (business["ok"] as? Bool) ?? ok
            let systemOK = systemDefault["ok"] as? Bool
            guard let systemOK, businessOK != systemOK else { return base }
            return base + (systemOK ? "。系统默认会话可以打开" : "。系统默认会话打不开")
        }
    }

    private struct CategoryList: Decodable { let items: [CategoryRow] }
    private struct CategoryRow: Decodable { let id: String }
    private struct PreviewList: Decodable { let items: [PreviewRow] }
    private struct PreviewRow: Decodable {
        let previewURL: URL
        enum CodingKeys: String, CodingKey { case previewURL = "preview_url" }
    }

    private static func probeGalleryImage(_ transport: DiagnosticTransport) async -> ImageProbe {
        let categoryURL = ServiceGate.join("v1/gallery/categories")
        let categories = await transport.business(categoryURL)
        guard categories.status == 200,
              let listed = try? JSONDecoder().decode(CategoryList.self, from: categories.data) else {
            let control = await transport.systemDefault(categoryURL)
            var failure = ImageProbe(error: categories.error.isEmpty ? "壁纸分类无法打开" : categories.error)
            failure.nserror = categories.nserror
            failure.host = categories.host
            failure.finalURL = categories.finalURL.isEmpty ? control.finalURL : categories.finalURL
            failure.redirects = control.redirects
            failure.metrics = control.metrics
            failure.trust = control.trust
            failure.business = categories.dictionary
            failure.systemDefault = control.dictionary
            return failure
        }
        for category in listed.items {
            let catalogURL = ServiceGate.join("v1/catalog/\(category.id)")
            let catalog = await transport.business(catalogURL)
            if catalog.status == 0 {
                let control = await transport.systemDefault(catalogURL)
                var failure = ImageProbe(url: catalogURL.absoluteString, resolved: catalogURL.absoluteString,
                                         host: catalog.host, finalURL: control.finalURL,
                                         error: catalog.error.isEmpty ? "图库列表无法打开" : catalog.error)
                failure.nserror = catalog.nserror
                failure.redirects = control.redirects
                failure.metrics = control.metrics
                failure.trust = control.trust
                failure.business = catalog.dictionary
                failure.systemDefault = control.dictionary
                return failure
            }
            guard catalog.status == 200,
                  let feed = try? JSONDecoder().decode(PreviewList.self, from: catalog.data),
                  let preview = feed.items.first?.previewURL else { continue }
            return await downloadPreview(preview, transport)
        }
        return ImageProbe(error: "后台没有可下载的图库图片")
    }

    private static func downloadPreview(_ preview: URL, _ transport: DiagnosticTransport) async -> ImageProbe {
        let resolved = ServiceClient.publicURL(preview)
        async let business = transport.business(resolved)
        async let systemDefault = transport.systemDefault(resolved)
        let primary = await business
        let control = await systemDefault
        let type = primary.contentType
        let magic = imageData(primary.data)
        var failure = ""
        if !primary.error.isEmpty {
            failure = primary.error
        } else if !(200..<300).contains(primary.status) {
            failure = "状态 \(primary.status)"
        } else if !magic {
            failure = "返回的不是图片（\(type.isEmpty ? "未知类型" : type)）"
        }
        return ImageProbe(
            url: preview.absoluteString, resolved: resolved.absoluteString, host: primary.host,
            finalURL: primary.finalURL, status: primary.status, milliseconds: primary.milliseconds,
            bytes: primary.bytes, contentType: type, error: failure, nserror: primary.nserror,
            redirects: control.redirects, metrics: control.metrics, trust: control.trust,
            business: primary.dictionary, systemDefault: control.dictionary
        )
    }

    private final class DiagnosticTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private final class State {
            var data = Data()
            var response: HTTPURLResponse?
            var error: Error?
            var metrics: URLSessionTaskMetrics?
            var redirects: [String] = []
            var trust: [[String: Any]] = []
            var continuation: CheckedContinuation<Void, Never>?
        }

        private let lock = NSLock()
        private var states: [Int: State] = [:]
        private var standard: URLSession!

        override init() {
            super.init()
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            config.waitsForConnectivity = false
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            standard = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        }

        func finish() {
            standard.finishTasksAndInvalidate()
        }

        func business(_ url: URL) async -> LinkProbe {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let start = Date()
            do {
                let (data, response) = try await GalleryAccess.data(for: request)
                return outcome(url: url, data: data, response: response as? HTTPURLResponse, error: nil, redirects: [], metrics: [:], trust: [],
                               milliseconds: NetworkCheck.elapsed(since: start), session: "URLSession.shared")
            } catch {
                return outcome(url: url, data: Data(), response: nil, error: error, redirects: [], metrics: [:], trust: [],
                               milliseconds: NetworkCheck.elapsed(since: start), session: "URLSession.shared")
            }
        }

        func systemDefault(_ url: URL) async -> LinkProbe {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let start = Date()
            let state = State()
            let task = standard.dataTask(with: request)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                state.continuation = continuation
                lock.lock()
                states[task.taskIdentifier] = state
                lock.unlock()
                task.resume()
            }
            lock.lock()
            states[task.taskIdentifier] = nil
            lock.unlock()
            return outcome(url: url, data: state.data, response: state.response, error: state.error,
                           redirects: state.redirects, metrics: NetworkCheck.metricRecord(state.metrics), trust: state.trust,
                           milliseconds: NetworkCheck.elapsed(since: start), session: "URLSessionConfiguration.default")
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let state = state(for: task) {
                let from = response.url?.absoluteString ?? ""
                let to = request.url?.absoluteString ?? ""
                state.redirects.append(from.isEmpty ? to : "\(from) -> \(to)")
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = challenge.protectionSpace.serverTrust, let state = state(for: task) {
                var trustError: CFError?
                let trusted = SecTrustEvaluateWithError(trust, &trustError)
                var record: [String: Any] = [
                    "host": challenge.protectionSpace.host,
                    "trusted": trusted,
                    "disposition": "performDefaultHandling"
                ]
                if let trustError {
                    record["error"] = NetworkCheck.errorRecord(trustError)
                }
                state.trust.append(record)
            }
            completionHandler(.performDefaultHandling, nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            state(for: dataTask)?.data.append(data)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            state(for: dataTask)?.response = response as? HTTPURLResponse
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            state(for: task)?.metrics = metrics
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let state = state(for: task) else { return }
            state.error = error
            let continuation = state.continuation
            state.continuation = nil
            continuation?.resume()
        }

        private func state(for task: URLSessionTask) -> State? {
            lock.lock()
            defer { lock.unlock() }
            return states[task.taskIdentifier]
        }

        private func outcome(url: URL, data: Data, response: HTTPURLResponse?, error: Error?, redirects: [String],
                             metrics: [String: Any], trust: [[String: Any]], milliseconds: Int, session: String) -> LinkProbe {
            let finalURL = response?.url?.absoluteString ?? ""
            let tree = error.map { NetworkCheck.errorRecord($0) } ?? [:]
            let description = (tree["description"] as? String) ?? ""
            let code = tree["code"] as? Int ?? 0
            let short = description.isEmpty ? "" : (code == 0 ? description : "\(description)（\(code)）")
            return LinkProbe(
                url: url.absoluteString, finalURL: finalURL, host: url.host ?? "",
                status: response?.statusCode ?? 0, milliseconds: milliseconds, bytes: data.count,
                contentType: response?.value(forHTTPHeaderField: "Content-Type") ?? "", data: data,
                error: String(short.prefix(180)), nserror: tree, redirects: redirects, metrics: metrics,
                trust: trust, session: session
            )
        }
    }

    private static func metricRecord(_ metrics: URLSessionTaskMetrics?) -> [String: Any] {
        guard let metrics else { return [:] }
        let transactions: [[String: Any]] = metrics.transactionMetrics.map { item in
            var row: [String: Any] = [
                "url": item.request.url?.absoluteString ?? "",
                "protocol": item.networkProtocolName ?? "",
                "proxy": item.isProxyConnection,
                "reusedConnection": item.isReusedConnection,
                "cellular": item.isCellular,
                "remoteAddress": item.remoteAddress ?? "",
                "remotePort": item.remotePort ?? 0
            ]
            func span(_ start: Date?, _ end: Date?) -> Int? {
                guard let start, let end else { return nil }
                return Int(end.timeIntervalSince(start) * 1000)
            }
            if let dns = span(item.domainLookupStartDate, item.domainLookupEndDate) { row["dnsMilliseconds"] = dns }
            if let connect = span(item.connectStartDate, item.connectEndDate) { row["connectMilliseconds"] = connect }
            if let tls = span(item.secureConnectionStartDate, item.secureConnectionEndDate) { row["tlsMilliseconds"] = tls }
            if let tlsVersion = item.negotiatedTLSProtocolVersion?.rawValue, tlsVersion != 0 {
                row["tlsVersion"] = tlsVersionName(tlsVersion)
            }
            if let response = item.response as? HTTPURLResponse { row["status"] = response.statusCode }
            return row
        }
        return [
            "taskMilliseconds": Int(metrics.taskInterval.duration * 1000),
            "redirectCount": metrics.redirectCount,
            "transactions": transactions
        ]
    }

    private static func tlsVersionName(_ version: UInt16) -> String {
        switch version {
        case 0x0301: return "TLS 1.0"
        case 0x0302: return "TLS 1.1"
        case 0x0303: return "TLS 1.2"
        case 0x0304: return "TLS 1.3"
        default: return "0x" + String(version, radix: 16)
        }
    }

    private static func errorRecord(_ error: Error, depth: Int = 0) -> [String: Any] {
        let ns = error as NSError
        var info: [String: Any] = [:]
        if depth < 5 {
            for (key, value) in ns.userInfo where key != NSUnderlyingErrorKey && key != NSMultipleUnderlyingErrorsKey {
                info[key] = plistValue(value, depth: depth + 1)
            }
        }
        var record: [String: Any] = [
            "domain": ns.domain,
            "code": ns.code,
            "description": ns.localizedDescription,
            "userInfo": info
        ]
        if depth < 5, let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            record["underlying"] = errorRecord(underlying, depth: depth + 1)
        }
        if depth < 5, let many = ns.userInfo[NSMultipleUnderlyingErrorsKey] as? [Error] {
            record["underlyingErrors"] = many.prefix(6).map { errorRecord($0, depth: depth + 1) }
        }
        return record
    }

    private static func plistValue(_ value: Any, depth: Int) -> Any {
        switch value {
        case let text as String:
            return String(text.prefix(400))
        case let number as NSNumber:
            return number
        case let url as URL:
            return url.absoluteString
        case let date as Date:
            return ISO8601DateFormatter().string(from: date)
        case let error as Error:
            return depth < 5 ? errorRecord(error, depth: depth + 1) : error.localizedDescription
        case let items as [Any]:
            return items.prefix(12).map { plistValue($0, depth: depth + 1) }
        case let object as [String: Any]:
            var copy: [String: Any] = [:]
            for (key, item) in object.prefix(20) { copy[key] = plistValue(item, depth: depth + 1) }
            return copy
        default:
            return String(String(describing: value).prefix(400))
        }
    }

    private static func imageData(_ data: Data) -> Bool {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        return data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    private static func elapsed(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    private static func pathFacts() async -> PathFacts {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "carvista.netpath")
            let lock = NSLock()
            var resumed = false
            func finish(_ facts: PathFacts) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                monitor.cancel()
                continuation.resume(returning: facts)
            }
            monitor.pathUpdateHandler = { path in
                let interface: String
                if path.usesInterfaceType(.wifi) { interface = "Wi-Fi" }
                else if path.usesInterfaceType(.cellular) { interface = "蜂窝" }
                else if path.usesInterfaceType(.wiredEthernet) { interface = "有线" }
                else { interface = path.status == .satisfied ? "其他" : "无" }
                finish(PathFacts(
                    status: path.status == .satisfied ? "可用" : "不可用",
                    interface: interface,
                    expensive: path.isExpensive,
                    constrained: path.isConstrained
                ))
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                finish(PathFacts(status: "未知", interface: "未知", expensive: false, constrained: false))
            }
        }
    }
}

