import SwiftUI
import UIKit
import Photos


struct CarPlayStatusCard: View {
    @EnvironmentObject private var model: WorkshopModel
    @State private var showCheck = false
    // nil means "no verdict yet": either a probe is running or none has finished,
    // and guessing here would be worse than saying 检测中.
    private var verdict: Bool? {
        if model.selfChecking || model.channelProbeRunning { return nil }
        return model.accessChannelUsable
    }
    private var verdictText: String {
        guard let verdict else { return "检测中" }
        return verdict ? "可用" : "不可用"
    }
    private var verdictColor: Color {
        guard let verdict else { return CanvasTheme.accent }
        return verdict ? .green : .orange
    }
    private var cacheValue: String {
        guard model.supportsCarPlaySystem else { return "当前系统不检测" }
        if model.selfChecking || !model.homeCacheCheckFinished { return "检索中" }
        guard let summary = model.homeCacheSummary, summary.wallpaperCount > 0 else { return "未检索到" }
        return "\(summary.wallpaperCount) 张 · \(summary.colorCount) 种颜色"
    }
    private var cacheDetail: String {
        let setup = "请在车机的「设置 → 壁纸」中切换内置壁纸，生成至少 \(model.requiredCacheColors) 种颜色的缓存。"
        if model.selfChecking { return "正在检查车机壁纸环境…" }
        guard model.hasAccessBackend else { return model.accessPreparationMessage }
        if let summary = model.homeCacheSummary, summary.wallpaperCount > 0 {
            return summary.colorCount < model.requiredCacheColors ? "颜色还不够，" + setup : "可以选用照片替换这些颜色。"
        }
        if !model.homeCacheCheckFinished { return "正在检索 CarPlay 壁纸…" }
        return "暂未检索到可用壁纸。" + setup
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("CarPlay 状态").font(.headline)
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Circle().fill(verdictColor).frame(width: 7, height: 7)
                    Text(verdictText).font(.caption.weight(.semibold)).foregroundStyle(verdictColor)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(verdictColor.opacity(0.12), in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("carplay.homeStatus")
            }.padding(.bottom, 4)
            statusRow(icon: "point.3.filled.connected.trianglepath.dotted", title: "访问通道",
                      value: model.accessChannelName, detail: model.accessChannelDetail,
                      tint: model.accessChannelUsable == false ? .orange : CanvasTheme.accent)
            Divider().padding(.leading, 42)
            statusRow(icon: "photo.on.rectangle.angled", title: "壁纸缓存", value: cacheValue,
                      detail: cacheDetail,
                      tint: (model.homeCacheSummary?.wallpaperCount ?? 0) > 0 ? .green : .orange)
            Group {
                if #available(iOS 16, *) {
                    ViewThatFits(in: .horizontal) {
                        actions(compact: false)
                        actions(compact: true)
                    }
                } else {
                    actions(compact: true)
                }
            }
            .font(.subheadline)
            .padding(.top, 14)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            .fullScreenCover(isPresented: $showCheck, onDismiss: model.refreshHomeCarPlayStatus) {
                CarPlaySelfCheckView()
            }
            .task { model.probeAccessChannel() }
    }
    private func actions(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Button { showCheck = true } label: {
                Label(compact ? "自检" : "CarPlay 自检", systemImage: "waveform.path.ecg")
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("CarPlay 自检")

            WallpaperRefreshButton(compact: compact)
                .buttonStyle(.bordered)
        }
    }

    private func statusRow(icon: String, title: String, value: String, detail: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(value).font(.caption.weight(.medium)).foregroundStyle(tint)
                }
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CarPlaySelfCheckView: View {
    @EnvironmentObject private var model: WorkshopModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedSigning = false
    @State private var savingReport = false
    @State private var saveReportMessage: String?
    private let cyan = CanvasTheme.accent
    private var supported: Bool { model.supportsCarPlaySystem }
    private var result: [String: Any] { model.selfCheckResult ?? [:] }
    private var evidence: [String: Any] { result["evidence"] as? [String: Any] ?? [:] }
    private var mapped: [String: Any] { evidence["mappedCache"] as? [String: Any] ?? [:] }
    private var checked: Bool { model.selfCheckDate != nil && !model.selfChecking }
    private var readable: Bool { mapped["listingSucceeded"] as? Bool == true }
    // Name the actual folder and the reason: "尚未确认" covered both a missing
    // cache and a refused read, which need completely different answers.
    private var mappedPathTail: String {
        let parts = (mapped["path"] as? String ?? "").split(separator: "/")
        return parts.suffix(2).joined(separator: "/")
    }
    private var accessDetail: String {
        guard checked else { return "等待检索" }
        if readable { return "目标壁纸目录可列出（\(mappedPathTail)）" }
        guard !model.root.isEmpty else { return "未定位 CarPlay 容器，无法检查壁纸目录" }
        if mapped["invalidDirectory"] as? Bool == true {
            return "壁纸缓存路径不是普通目录（\(mappedPathTail)）"
        }
        if let errnoValue = mapped["statErrno"] as? NSNumber {
            let code = errnoValue.intValue
            if code == ENOENT { return "车机还没有生成壁纸缓存（\(mappedPathTail)）" }
            return "缓存目录不可访问：errno \(code)（\(mappedPathTail)）"
        }
        if let error = mapped["listingError"] as? String { return "目录读取失败：\(error)" }
        return "壁纸目录状态未知，请导出诊断报告"
    }
    private var count: Int { model.targets.filter(\.editable).count }
    private var cacheDetail: String {
        guard checked else { return "等待检索" }
        guard !model.root.isEmpty else { return "未定位容器，无法检索壁纸缓存" }
        if !readable {
            if let errnoValue = mapped["statErrno"] as? NSNumber, errnoValue.intValue == ENOENT {
                return "尚未生成壁纸缓存，请到车机切换内置壁纸"
            }
            return "壁纸目录不可读，无法统计缓存颜色"
        }
        let summary = "已检索到\(model.cacheColorCount)种颜色"
        return model.hasRequiredCacheColors ? summary : summary + "，请到车机上点击生成缓存"
    }
    private var ready: Bool { model.carPlayReady }
    // The carrier step needs the app's own Documents to be a FileProvider domain,
    // which depends on two Info.plist keys. A signing tool that rewrites Info.plist
    // silently drops them, and the result looks exactly like "handshake fine, every
    // resolve refused" — so the app reports what its own bundle actually contains.
    private var environmentIssue: String? {
        let info = Bundle.main.infoDictionary ?? [:]
        var missing: [String] = []
        if (info["UIFileSharingEnabled"] as? Bool) != true { missing.append("UIFileSharingEnabled") }
        if (info["LSSupportsOpeningDocumentsInPlace"] as? Bool) != true { missing.append("LSSupportsOpeningDocumentsInPlace") }
        if !missing.isEmpty {
            return "安装包未开启 \(missing.joined(separator: "、"))，重签时 Info.plist 被改写了，请用原始包重新签名"
        }
        if !FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Documents") {
            return "Documents 目录尚不存在，重新打开 App 后再检测一次"
        }
        return nil
    }
    // When worse_query is gone — no App Group, or a system it no longer answers
    // on — the Hotd0g handshake decides this row; before the probe finishes it
    // stays neutral instead of showing a stale verdict.
    private var accessChannelGood: Bool? {
        if model.worseQueryAvailable { return true }
        guard checked, let probe = result["hotd0g"] as? [String: Any] else { return nil }
        return probe["ok"] as? Bool == true
    }
    var body: some View {
        CompatibleNavigation {
            ScrollView { reportContent }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .foregroundStyle(.primary).tint(cyan)
            .navigationTitle("CarPlay 自检").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
            .safeAreaInset(edge: .bottom) {
                if supported {
                    HStack(spacing: 12) {
                        Button(model.selfChecking ? "正在检测…" : "重新检测") { start() }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                            .disabled(model.busy || model.selfChecking || savingReport)
                        Button { saveReport() } label: {
                            Label(savingReport ? "正在保存…" : "保存长图", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.selfChecking || savingReport)
                        .accessibilityLabel("保存完整自检图片到相册")
                    }.padding().frame(maxWidth: .infinity).background(.ultraThinMaterial)
                }
            }
            .task { if supported { start() } }
            .alert("保存自检长图", isPresented: Binding(
                get: { saveReportMessage != nil },
                set: { if !$0 { saveReportMessage = nil } }
            )) {
                Button("好", role: .cancel) { saveReportMessage = nil }
            } message: {
                Text(saveReportMessage ?? "")
            }
            .preferredColorScheme(.light)
        }
    }
    // 屏幕上的 ScrollView 与离屏长图共用这份内容，确保未滚动到的检查项也会导出。
    @ViewBuilder private var reportContent: some View {
        VStack(spacing: 22) {
            if supported {
                CarPlayRadarHeader(scanning: model.selfChecking, ready: ready, checked: checked,
                                   hasPreviousCheck: model.lastSelfCheckDate != nil)
                    .padding(.top, 12)
            }
            VStack(spacing: 0) {
                row("设备信息", detail: deviceDescription, good: true)
                row("CarVista 版本", detail: model.appVersion, good: true)
                row("iOS 系统", detail: "iOS \(UIDevice.current.systemVersion)", good: supported)
                row("App 兼容性", detail: "支持 \(CarPlayCompatibility.appSupportSummary)", good: true)
                if supported {
                    if !model.worseQueryAvailable {
                        if model.hotd0gRequiresCarrier {
                            row("运行环境", detail: environmentIssue ?? "文件共享与就地打开已开启", good: environmentIssue == nil)
                        } else {
                            row("运行环境", detail: "当前系统使用普通 bookmark 授权，无需 FileProvider 载体", good: true)
                        }
                    }
                    row("CarPlay 壁纸操作", detail: "当前系统可检测写入通道", good: true)
                    row("写入通道", detail: model.accessChannelStatus, good: accessChannelGood)
                    if checked, let failure = model.hotd0gFailureDetail {
                        // The stage names the step that refused: carrier means
                        // the FileProvider bookmark is missing, resolve means
                        // the daemon answered but handed back no scope.
                        row("最近授权失败", detail: failure, good: false)
                    }
                    if !model.worseQueryAvailable {
                        row("签名匹配", detail: model.signingStatus, good: model.signingMatches,
                            copy: model.signingMatches == true ? nil : model.signingSuggestedBundleID)
                    }
                    row("实际访问权限", detail: accessDetail, good: checked ? readable : nil)
                    row("CarPlay 容器", detail: checked ? model.root.isEmpty ? "未定位，请重新检测" : "已定位并确认身份" : "等待检索", good: checked ? !model.root.isEmpty : nil)
                    row("壁纸缓存", detail: cacheDetail,
                        good: checked ? model.hasRequiredCacheColors : nil)
                } else {
                    row("CarPlay 壁纸操作", detail: model.accessPreparationMessage, good: false)
                    row("写入通道", detail: "未检测", good: nil)
                    row("壁纸缓存", detail: "未检测", good: nil)
                    row("可用功能", detail: CarPlayCompatibility.olderSystemFeatures, good: true)
                }
            }.background(Color.white, in: RoundedRectangle(cornerRadius: 20))
            if supported && checked && !ready && !model.hasRequiredCacheColors {
                VStack(alignment: .leading, spacing: 10) {
                    Label("下一步", systemImage: "arrow.right.circle").font(.headline)
                    Text((result["message"] as? String).flatMap { result["ok"] as? Bool == false ? $0 : nil } ?? (!model.hasAccessBackend ? model.accessPreparationMessage : "请连接 CarPlay，在车机设置中切换不同颜色的系统壁纸，再返回重新检测。"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if model.hasAccessBackend && count == 0 {
                        Button("继续定位容器") { model.scan(deep: true) }.disabled(model.busy)
                        Text("首次完整定位可能需要数分钟，完成后请重新自检。 ").font(.caption)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
            }
            if supported {
                Text("自检检查手机内的访问与文件状态；车机是否显示新壁纸，需要连接后确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(maxWidth: 680).frame(maxWidth: .infinity)
    }
    private var deviceDescription: String {
        IPhoneModelNames.byIdentifier[ServiceClient.machine] ?? UIDevice.current.model
    }
    private func start() { copiedSigning = false; model.runSelfCheck() }
    private func saveReport() {
        guard !savingReport else { return }
        savingReport = true
        guard let image = renderReportImage() else {
            savingReport = false
            saveReportMessage = "无法生成完整自检图片，请重新打开自检页后再试。"
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    savingReport = false
                    saveReportMessage = "请在系统设置中允许 CarVista 添加照片，然后再保存。"
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, error in
                DispatchQueue.main.async {
                    savingReport = false
                    saveReportMessage = success
                        ? "完整自检长图已保存到相册，可以发送给开发者。"
                        : "保存失败：\(error?.localizedDescription ?? "请重试")"
                }
            }
        }
    }
    private func renderReportImage() -> UIImage? {
        let exportContent = reportContent
            .background(Color(uiColor: .systemGroupedBackground))
            .foregroundStyle(.primary).tint(cyan)
            .environment(\.accessibilityReduceMotion, true)
            .environmentObject(model)
            .preferredColorScheme(.light)
        let controller = UIHostingController(rootView: exportContent)
        controller.view.backgroundColor = .systemGroupedBackground
        let width = max(UIScreen.main.bounds.width, 320)
        let fitting = controller.sizeThatFits(in: CGSize(
            width: width, height: CGFloat.greatestFiniteMagnitude
        ))
        guard fitting.height.isFinite, fitting.height > 0 else { return nil }
        let size = CGSize(width: width, height: fitting.height)
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = true
        format.preferredRange = .standard
        var rendered = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            rendered = controller.view.drawHierarchy(
                in: controller.view.bounds, afterScreenUpdates: true
            )
        }
        return rendered ? image : nil
    }
    private func row(_ title: String, detail: String, good: Bool?, copy: String? = nil) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let copy = copy {
                Button {
                    UIPasteboard.general.string = copy
                    copiedSigning = true
                } label: {
                    Label(copiedSigning ? "已复制" : "复制", systemImage: copiedSigning ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("复制 bundle id \(copy)")
            }
            Image(systemName: good == true ? "checkmark.circle.fill" : good == false ? "exclamationmark.circle.fill" : "circle.dotted")
                .foregroundStyle(good == true ? Color.green : good == false ? Color.orange : cyan)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CarPlayRadarHeader: View {
    let scanning: Bool
    let ready: Bool
    let checked: Bool
    let hasPreviousCheck: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let cyan = CanvasTheme.accent
    var body: some View {
        VStack(spacing: 14) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !scanning || reduceMotion)) { context in
                let t = scanning && !reduceMotion ? context.date.timeIntervalSinceReferenceDate : 0
                ZStack {
                    Circle().fill(RadialGradient(colors: [cyan.opacity(0.12), .clear], center: .center, startRadius: 40, endRadius: 145))
                    Circle().stroke(cyan.opacity(0.12), lineWidth: 1).padding(10)
                    Circle().stroke(cyan.opacity(0.24), style: StrokeStyle(lineWidth: 2, dash: [1, 7])).padding(17)
                    ForEach(0..<12, id: \.self) { index in
                        Rectangle().fill(cyan.opacity(index.isMultiple(of: 3) ? 0.85 : 0.3))
                            .frame(width: index.isMultiple(of: 3) ? 3 : 1, height: index.isMultiple(of: 3) ? 13 : 7)
                            .offset(y: -112).rotationEffect(.degrees(Double(index) * 30))
                    }
                    Circle().trim(from: 0.04, to: 0.29).stroke(cyan, style: StrokeStyle(lineWidth: 3, lineCap: .square))
                        .padding(30).rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 20) * 18))
                        .shadow(color: cyan.opacity(0.6), radius: 7)
                    Circle().trim(from: 0.42, to: 0.82).stroke(cyan.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .square))
                        .padding(37).rotationEffect(.degrees(-t.truncatingRemainder(dividingBy: 12) * 30))
                    if scanning {
                        Circle().fill(AngularGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.73), .init(color: cyan.opacity(0.2), location: 0.98), .init(color: cyan.opacity(0.5), location: 1)], center: .center))
                            .padding(43).rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 4) * 90))
                    }
                    Circle().fill(Color.white).padding(57)
                    Circle().stroke(cyan.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [3, 4])).padding(52)
                    VStack(spacing: 9) {
                        Image(systemName: scanning ? "waveform.path.ecg" : ready ? "checkmark.shield.fill" : "car.side.fill")
                            .font(.system(size: 26, weight: .light)).foregroundStyle(ready ? Color.green : cyan)
                        Text(scanning ? "正在检测" : ready ? "已准备好" : checked ? "需要处理" : hasPreviousCheck ? "待复查" : "等待自检")
                            .font(.system(size: 19, weight: .semibold)).foregroundStyle(.primary)
                        Text(scanning ? "SCANNING" : ready ? "SYSTEM READY" : "CARPLAY CHECK")
                            .font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(1.5).foregroundStyle(cyan.opacity(0.7))
                    }
                }.frame(width: 260, height: 260)
                    .scaleEffect(0.8)
                    .frame(width: 208, height: 208)
                    .clipped()
            }
            Text(scanning ? "正在检索权限、容器与壁纸文件" : ready ? "访问与壁纸缓存检查通过" : "查看下方环境检查结果")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
