// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import UserNotifications

struct WallpaperRecoveryLogSection: View {
    private struct ExportFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    let appVersion: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var events: [WallpaperRecoveryEvent] = []
    @State private var readFailed = false
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var exportFile: ExportFile?
    @State private var temporaryExportURL: URL?
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var requestingNotifications = false
    @State private var notificationRequestFailed = false

    var body: some View {
        Section {
            if readFailed {
                Text("暂时无法读取本机日志").foregroundStyle(.secondary)
            } else {
                let lastCheck = events.last { $0.kind == .checked }
                let lastRun = events.last { $0.source == .background && $0.kind == .started }
                let lastRepair = events.last { $0.check?.hasRestoredWallpapers == true }
                summaryRow("最近检查", event: lastCheck, empty: "暂无检查记录", showResult: true)
                let hasBackgroundRequest = events.contains { $0.source == .background && $0.kind == .requested }
                let backgroundStatus = hasBackgroundRequest ? "曾提交请求，暂无运行记录" : "暂无运行记录"
                summaryRow("最近后台运行", event: lastRun, empty: backgroundStatus, showResult: false)
                summaryRow("最近补回", event: lastRepair, empty: "暂无补回记录", showResult: true)
            }
            Button {
                if notificationStatus == .notDetermined {
                    requestNotifications()
                } else if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label(notificationStatus == .notDetermined ? "开启后台补回通知" : "管理后台补回通知",
                      systemImage: "bell")
            }
            .disabled(requestingNotifications)
            NavigationLink("查看日志") { WallpaperRecoveryTimeline() }
            Button {
                exportLog()
            } label: {
                if exporting {
                    Label("正在准备日志…", systemImage: "square.and.arrow.up")
                } else {
                    Label("导出日志", systemImage: "square.and.arrow.up")
                }
            }
            .disabled(exporting || temporaryExportURL != nil)
        } header: {
            Text("壁纸恢复日志")
        } footer: {
            Text("保留最近 14 天内的记录。可离线导出并存储到「文件」。")
        }
        .task { await refresh() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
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
