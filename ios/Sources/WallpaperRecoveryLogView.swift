// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import UserNotifications

struct WallpaperRecoveryLogSection: View {
    let appVersion: String
    @Environment(\.scenePhase) private var phase
    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var events: [WallpaperRecoveryEvent] = []
    @State private var readFailed = false
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var exportURL: URL?
    @State private var sharing = false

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
                let backgroundStatus = hasBackgroundRequest ? "已提交，暂无运行记录" : "暂无运行记录"
                summaryRow("最近后台运行", event: lastRun, empty: backgroundStatus, showResult: false)
                summaryRow("最近补回", event: lastRepair, empty: "暂无补回记录", showResult: true)
            }
            NavigationLink("查看日志") { WallpaperRecoveryTimeline() }
            if notificationStatus == .notDetermined {
                Button("允许补回通知") {
                    Task {
                        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                        await refreshNotificationStatus()
                    }
                }
            } else if notificationStatus == .denied {
                Button("打开补回通知设置") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            Button {
                exportLog()
            } label: {
                if exporting {
                    Label("正在准备日志…", systemImage: "square.and.arrow.up")
                } else {
                    Label("导出日志", systemImage: "square.and.arrow.up")
                }
            }
            .disabled(exporting)
        } header: {
            Text("壁纸恢复日志")
        } footer: {
            Text("保留最近 14 天内的记录。可离线导出并存储到「文件」。")
        }
        .task {
            await refresh()
            await refreshNotificationStatus()
        }
        .onChange(of: phase) { _, state in
            if state == .active { Task { await refreshNotificationStatus() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: WallpaperRecoveryLog.didWrite)) { _ in
            Task { await refresh() }
        }
        .sheet(isPresented: $sharing, onDismiss: removeExport) {
            if let exportURL { RecoveryLogShareSheet(url: exportURL) }
        }
        .alert("暂时无法导出日志", isPresented: $exportFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请解锁设备并重试。")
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

    private func refreshNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func exportLog() {
        exporting = true
        let iOSVersion = UIDevice.current.systemVersion
        Task {
            defer { exporting = false }
            do {
                let snapshot = try await WallpaperRecoveryLog.shared.snapshot()
                let report = WallpaperRecoveryExport(events: snapshot, appVersion: appVersion, iOSVersion: iOSVersion)
                exportURL = try await Task.detached(priority: .utility) { try report.writeTemporaryFile() }.value
                sharing = true
            } catch {
                exportFailed = true
            }
        }
    }

    private func removeExport() {
        if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
        exportURL = nil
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
                        if let earliest = event.earliest, event.kind == .requested {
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
