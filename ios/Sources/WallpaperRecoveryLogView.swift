// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import UserNotifications

struct WallpaperBackgroundRecoveryView: View {
    private struct ExportFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    let appVersion: String
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var model: WorkshopModel
    @State private var events: [WallpaperRecoveryEvent] = []
    @State private var readFailed = false
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var exportFile: ExportFile?
    @State private var temporaryExportURL: URL?
    @State private var refreshStatus: UIBackgroundRefreshStatus?
    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var requestingNotifications = false
    @State private var notificationRequestFailed = false

    var body: some View {
        List {
            if model.supportsCarPlaySystem {
                Section("为什么需要补回") {
                    Text("iOS 有时会清理 CarPlay 的壁纸缓存，导致已经应用的自定义壁纸丢失。CarVista 会在检查到壁纸缺失时，尝试用已有备份自动补回。")
                        .font(.subheadline)
                }
                Section("两种自动补回方式") {
                    recoveryMethod("打开 App 时补回",
                                   description: "每次打开或返回 CarVista 时，App 会自动检查壁纸。平时经常打开 CarVista，靠这项检查即可。")
                    recoveryMethod("长时间没打开 App 时补回",
                                   description: "iOS 安排后台任务时，CarVista 也会检查并尝试补回。执行时间由 iOS 决定。")
                }
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("请不要上滑关闭CarVista", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(.primary)
                            .symbolRenderingMode(.multicolor)
                            .accessibilityAddTraits(.isHeader)
                        Text("用完直接回到主屏幕或锁屏即可。在多任务界面上滑划掉 CarVista 后，iOS 可能不会再启动后台任务，壁纸缺失时也可能无法自动补回。如果已经划掉，重新打开一次 CarVista 即可恢复前台检查，并重新安排后台任务。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    CompatibleValueRow("后台 App 刷新", value: refreshStatusText)
                    if readFailed {
                        Text("暂时无法读取本机日志").foregroundStyle(.secondary)
                    } else {
                        let lastRun = events.last { $0.source == .background && $0.kind == .started }
                        let lastRepair = events.last { $0.source == .background && $0.check?.hasRestoredWallpapers == true }
                        summaryRow("最近后台运行", event: lastRun, empty: "暂无运行记录", showResult: false)
                        summaryRow("最近后台补回", event: lastRepair, empty: "暂无补回记录", showResult: true)
                    }
                } header: {
                    Text("运行状态")
                } footer: {
                    if refreshStatus == .denied {
                        Text("请在 iPhone 的「设置 → 通用 → 后台 App 刷新」中开启 CarVista 的后台刷新。")
                    }
                }
                Section {
                    if let notificationStatus {
                        Button {
                            if notificationStatus == .notDetermined {
                                requestNotifications()
                            } else {
                                let settingsURL: String
                                if #available(iOS 16, *) {
                                    settingsURL = UIApplication.openNotificationSettingsURLString
                                } else {
                                    settingsURL = UIApplication.openSettingsURLString
                                }
                                if let url = URL(string: settingsURL) { UIApplication.shared.open(url) }
                            }
                        } label: {
                            Label(notificationStatus == .notDetermined ? "开启补回通知" : "管理补回通知", systemImage: "bell")
                        }
                        .disabled(requestingNotifications)
                    }
                } header: {
                    Text("补回通知")
                } footer: {
                    Text("后台实际补回壁纸后，可以收到 iPhone 通知。")
                }
            } else {
                Section("当前系统") {
                    Text(model.accessPreparationMessage)
                    Text(CarPlayCompatibility.olderSystemFeatures).foregroundStyle(.secondary)
                }
            }
            Section {
                NavigationLink("查看日志") { WallpaperRecoveryTimeline() }
                Button {
                    exportLog()
                } label: {
                    Label(exporting ? "正在准备日志…" : "导出日志", systemImage: "square.and.arrow.up")
                }
                .disabled(exporting || temporaryExportURL != nil)
            } header: {
                Text("壁纸恢复日志")
            } footer: {
                Text("保留最近 14 天内的记录。可离线导出并存储到「文件」。")
            }
        }
        .navigationTitle("自动壁纸补回")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            refreshStatus = UIApplication.shared.backgroundRefreshStatus
            notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)) { _ in
            refreshStatus = UIApplication.shared.backgroundRefreshStatus
        }
        .onReceive(NotificationCenter.default.publisher(for: WallpaperRecoveryLog.didWrite)) { _ in
            Task { await refresh() }
        }
        .sheet(item: $exportFile, onDismiss: removeExport) { file in
            RecoveryLogShareSheet(url: file.url)
        }
        .alert("暂时无法导出日志", isPresented: $exportFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请解锁设备并重试。")
        }
        .alert("暂时无法开启后台补回通知", isPresented: $notificationRequestFailed) {
            Button("好", role: .cancel) {}
        }
    }

    private func recoveryMethod(_ title: String, description: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(description).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var refreshStatusText: String {
        guard let refreshStatus else { return "正在检查…" }
        switch refreshStatus {
        case .available: return "可用"
        case .denied: return "未开启"
        case .restricted: return "受系统限制"
        @unknown default: return "未知"
        }
    }

    private func requestNotifications() {
        requestingNotifications = true
        Task {
            defer { requestingNotifications = false }
            let center = UNUserNotificationCenter.current()
            do {
                _ = try await center.requestAuthorization(options: [.alert])
                notificationStatus = await center.notificationSettings().authorizationStatus
            } catch {
                notificationRequestFailed = true
            }
        }
    }

    private func summaryRow(_ title: String, event: WallpaperRecoveryEvent?, empty: String, showResult: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            if let event {
                Text(event.date.formatted(date: .abbreviated, time: .shortened) + (showResult ? " · " + event.summary : ""))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(empty).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() async {
        do {
            events = try await WallpaperRecoveryLog.shared.snapshot()
            readFailed = false
        } catch {
            readFailed = true
        }
    }

    private func exportLog() {
        exporting = true
        let iOSVersion = UIDevice.current.systemVersion
        Task {
            defer { exporting = false }
            do {
                let backgroundRefresh = await WallpaperBackgroundRecovery.shared.refreshSnapshot()
                let snapshot = try await WallpaperRecoveryLog.shared.snapshot()
                let report = WallpaperRecoveryExport(events: snapshot, appVersion: appVersion, iOSVersion: iOSVersion,
                                                     backgroundRefresh: backgroundRefresh)
                let url = try await Task.detached(priority: .utility) { try report.writeTemporaryFile() }.value
                temporaryExportURL = url
                exportFile = ExportFile(url: url)
            } catch {
                exportFailed = true
            }
        }
    }

    private func removeExport() {
        if let temporaryExportURL { try? FileManager.default.removeItem(at: temporaryExportURL) }
        temporaryExportURL = nil
    }
}

private struct WallpaperRecoveryTimeline: View {
    private enum Filter: String, CaseIterable {
        case all = "全部", connection = "连车", background = "后台", failures = "失败"

        func includes(_ event: WallpaperRecoveryEvent) -> Bool {
            switch self {
            case .all: return true
            case .connection: return event.source == .connection
            case .background: return event.source == .background
            case .failures: return event.isFailure
            }
        }
    }

    @State private var events: [WallpaperRecoveryEvent] = []
    @State private var filter: Filter = .all
    @State private var readFailed = false

    var body: some View {
        List {
            Picker("筛选", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            let visible = events.reversed().filter { filter.includes($0) }
            if readFailed {
                Text("暂时无法读取本机日志").foregroundStyle(.secondary)
            } else if visible.isEmpty {
                Text("暂无符合条件的记录").foregroundStyle(.secondary)
            } else {
                ForEach(visible) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.summary)
                        Text(event.date.formatted(date: .abbreviated, time: .standard) + " · " + event.source.label)
                            .font(.footnote).foregroundStyle(.secondary)
                        if let earliest = event.earliest {
                            let label = event.source == .connection ? "预计复查时间 " : "最早可运行时间 "
                            Text(label + earliest.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let code = event.code, event.kind == .schedulerError {
                            Text(code).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("壁纸恢复日志")
        .task { await refresh() }
        .refreshable { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: WallpaperRecoveryLog.didWrite)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        do {
            events = try await WallpaperRecoveryLog.shared.snapshot()
            readFailed = false
        } catch {
            readFailed = true
        }
    }
}

private struct RecoveryLogShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
